#!/usr/bin/env bash
#
# Phase 5 - build gem5, then sweep the WIB across window sizes.
#
# Usage:
#   ./run_wib_sweep.sh [label] [-- extra config args...]
#
# Every (arm, benchmark) pair is a numbered test. DRY_RUN=1 lists the numbers.
# The sweep stops at the first failure and dumps the logs for that test.
#
# Layout:
#   results/<label>/sweep.log                     master log
#   results/<label>/build.log                     scons output
#   results/<label>/plan.txt                      numbered test list
#   results/<label>/summary.csv                   collected stats
#   results/<label>/<arm>/<bench>/cmd.txt         exact command
#   results/<label>/<arm>/<bench>/run.log         gem5 stdout+stderr
#   results/<label>/<arm>/<bench>/exit_code       gem5 exit status
#   results/<label>/<arm>/<bench>/{stats.txt,simout,simerr,config.ini}
#
# Knobs:
#   ROB_SIZES   default "256 512 1024 2048 4096"
#   WIB_SIZES   default = ROB_SIZES
#   IQ_SIZES    issue-queue sizes, default "32 64 128": the config
#               default up to 128, swept inside every WIB size so each
#               WIB arm has a same-IQ control to be read against. This
#               triples the arm count against a single IQ size. Set
#               IQ_SIZES=32 for the old one-IQ plan. 128 is the top on
#               purpose: at 256 the stock gem5 IEW writeback buffer
#               overflows unless FCS grows too (see FCS).
#   FCS         --forward-com-size per arm, 0 = auto (max(5, iq/8)).
#               IEW aborts when more than writeback-width *
#               forward-com-size instructions write back in one cycle,
#               which a large IQ provokes; auto keeps that headroom.
#               It is a buffer depth only: IPC and cycles are unchanged.
#   BENCHES     default "lbm_s mcf_s bwaves_s exchange2_s nab_s"
#   JOBS        concurrent gem5 processes, default 8
#   GEM5        default ./build/ECE565-X86/gem5.opt
#   BUILD       1 = scons first, default 1
#   START_AT    first test number to run, default 1
#   END_AT      last test number to run, default = last
#   ONLY        run only these tests; a list of numbers and inclusive
#               ranges, so a selection can be discontinuous:
#                 ONLY=17              just one
#                 ONLY=3,7,20          three separate tests
#                 ONLY=10-14           a range
#                 ONLY=3,7,10-14,41-   mixed; a trailing dash means "to
#                                      the last test", a leading dash
#                                      means "from the first"
#   SKIP        same syntax, for tests to leave out. Applied after ONLY,
#               so ONLY=1-30 SKIP=7,12-14 runs 1-30 except 7 and 12-14.
#   BENCH_DIR   where the benchmarks live, default ./benches
#   BENCH_CHECK 1 = refuse to start when a benchmark is missing, default 1
#   WIB_GE_ROB  1 = skip arms where WIB < ROB, default 0
#   CONTROLS    1 = run the WIB-off arms, default 1
#   SKIP_DONE   1 = skip tests that already finished, default 1
#   KEEP_GOING  1 = do not stop on failure, default 0
#   DRY_RUN     1 = print the numbered plan and exit
#   MEM_SIZE    per-run gem5 memory, e.g. 4GB; empty = auto from cgroup
#   MOLD        1 = link with mold when it is on PATH, default 1
#   FF          1 = pass --enable-fast-forward (forces 1B + 100M).
#               0 = omit it so --ff-instructions / --sim-instructions
#               in the extra args actually take effect.
#   PIN         1 = pin each run to its own core via taskset, default 1
#
# Examples:
#   DRY_RUN=1 ./run_wib_sweep.sh plan
#   ./run_wib_sweep.sh full
#   START_AT=63 ./run_wib_sweep.sh full
#   ONLY=17 BUILD=0 ./run_wib_sweep.sh full
#   ONLY=3,7,10-14,41- SKIP=12 BUILD=0 ./run_wib_sweep.sh full
#   IQ_SIZES=32 ./run_wib_sweep.sh full        the old single-IQ plan
#   FF=0 ./run_wib_sweep.sh quick -- --ff-instructions 1000000000 \
#                                    --sim-instructions 10000000

set -u -o pipefail

LABEL=${1:-wib_sweep}
shift || true
[ "${1:-}" = "--" ] && shift
EXTRA=("$@")

ROB_SIZES=${ROB_SIZES:-"256 512 1024 2048 4096"}
WIB_SIZES=${WIB_SIZES:-$ROB_SIZES}
#////
IQ_SIZES=${IQ_SIZES:-"32 64 128"}
FCS=${FCS:-0}
#////
BENCHES=${BENCHES:-"lbm_s mcf_s bwaves_s exchange2_s nab_s"}
JOBS=${JOBS:-8}
GEM5=${GEM5:-./build/ECE565-X86/gem5.opt}
BUILD=${BUILD:-1}
START_AT=${START_AT:-1}
END_AT=${END_AT:-0}
ONLY=${ONLY:-0}
SKIP=${SKIP:-}
BENCH_DIR=${BENCH_DIR:-benches}
BENCH_CHECK=${BENCH_CHECK:-1}
WIB_GE_ROB=${WIB_GE_ROB:-0}
CONTROLS=${CONTROLS:-1}
SKIP_DONE=${SKIP_DONE:-1}
KEEP_GOING=${KEEP_GOING:-0}
DRY_RUN=${DRY_RUN:-0}
MEM_SIZE=${MEM_SIZE:-}
MOLD=${MOLD:-1}
FF=${FF:-1}
PIN=${PIN:-1}

cd "$(dirname "$0")" || exit 1

#////
# The spec config rewrites the eceprog benchmark paths to this directory.
# Export it as an absolute path so a run does not depend on the directory
# gem5 happened to start in.
BENCH_ABS=$( (cd "$BENCH_DIR" 2>/dev/null && pwd) || true )
export GEM5_BENCHES=${BENCH_ABS:-$BENCH_DIR}
#////

OUT=results/$LABEL
CONFIG=configs/spec/spec_se_project_config.py
LOG=$OUT/sweep.log
NPROC=$( (command -v nproc >/dev/null && nproc) || echo 4 )

#////
GB=$((1024 * 1024 * 1024))
MEMLIMIT=$( (cat /sys/fs/cgroup/memory.max ||
             cat /sys/fs/cgroup/memory/memory.limit_in_bytes) 2>/dev/null )
case ${MEMLIMIT:-max} in
  *[!0-9]*) MEMLIMIT=0 ;;
esac
[ "$MEMLIMIT" -gt $((2000 * GB)) ] 2>/dev/null && MEMLIMIT=0

MEMNOTE=unlimited
JOBS_WANTED=$JOBS
if [ "$MEMLIMIT" -gt 0 ]; then
  MEM_GB=$((MEMLIMIT / GB))
  if [ -z "$MEM_SIZE" ]; then
    MEM_SIZE=4GB
    [ "$MEM_GB" -lt 6 ] && MEM_SIZE=2GB
  fi
  PER=$((${MEM_SIZE%%[Gg]*} + 1))
  FIT=$((MEM_GB / PER))
  [ "$FIT" -lt 1 ] && FIT=1
  [ "$JOBS" -gt "$FIT" ] && JOBS=$FIT
  MEMNOTE="${MEM_GB}GB cgroup, ${MEM_SIZE}/run, fits $FIT"
fi
MEM_ARGS=()
[ -n "$MEM_SIZE" ] && MEM_ARGS=(--mem-size "$MEM_SIZE")

FF_ARGS=()
[ "$FF" = "1" ] && FF_ARGS=(--enable-fast-forward)
#////
mkdir -p "$OUT" || exit 1

say() { printf '%s\n' "$*" | tee -a "$LOG"; }
die() { printf '\n!! %s\n' "$*" | tee -a "$LOG" >&2; exit 1; }

#////
# ONLY and SKIP take a list of test numbers and inclusive ranges, which
# is what lets a selection be discontinuous: "3,7,10-14,41-". An absent
# bound means the plan's edge, so "-5" is 1..5 and "41-" is 41..last.
# Commas or spaces separate entries.
spec_check() {
  local part lo hi
  local IFS=', '
  for part in $2; do
    case $part in
      -)          die "$1: a lone '-' is not a range" ;;
      *-*-*)      die "$1: '$part' has too many dashes" ;;
      *[!0-9-]*)  die "$1: '$part' is not a number or a range" ;;
    esac
    case $part in
      *-*)
        lo=${part%%-*}; hi=${part#*-}
        if [ -n "$lo" ] && [ -n "$hi" ] && [ "$lo" -gt "$hi" ]; then
          die "$1: range '$part' runs backwards"
        fi
        ;;
    esac
  done
}

in_spec() {
  local n=$1 part lo hi
  local IFS=', '
  for part in $2; do
    case $part in
      *-*)
        lo=${part%%-*}; hi=${part#*-}
        [ -z "$lo" ] && lo=1
        [ -z "$hi" ] && hi=${TOTAL:-999999}
        [ "$n" -ge "$lo" ] && [ "$n" -le "$hi" ] && return 0
        ;;
      *)
        [ "$n" = "$part" ] && return 0 ;;
    esac
  done
  return 1
}
#////

DIRTY=""
[ -n "$(git status --porcelain 2>/dev/null)" ] && DIRTY=" (dirty)"

say "=============================================================="
say "label      $LABEL"
say "started    $(date '+%F %T')"
say "host       $(hostname 2>/dev/null) / $NPROC cores"
say "memory     $MEMNOTE"
say "git        $(git rev-parse --short HEAD 2>/dev/null) $(git rev-parse --abbrev-ref HEAD 2>/dev/null)$DIRTY"
say "extra      ${EXTRA[*]:-none}"
say "fastfwd    $( [ "$FF" = "1" ] && echo "--enable-fast-forward (1B + 100M, overrides any -ff/-sim in extra)" || echo "off (extra args control it)" )"

#////
[ "$ONLY" = "0" ] && ONLY=""
spec_check ONLY "$ONLY"
spec_check SKIP "$SKIP"
#////

#////
# The issue queue is the window the WIB is meant to relieve, so it is a
# sweep dimension in its own right, swept by default from the config
# default up to 128. Several IQ sizes give each arm an _iq<N> suffix;
# IQ_SIZES=32 collapses that back to the old single-IQ arm names.
NIQ=$(printf %s "$IQ_SIZES" | wc -w)

# Headroom for the IEW writeback buffer, which a large IQ overflows.
fcs_for() {
  if [ "$FCS" != "0" ]; then printf %s "$FCS"; return; fi
  local v=$(( $1 / 8 ))
  [ "$v" -lt 5 ] && v=5
  printf %s "$v"
}

# One arm name per (ROB, WIB, IQ). The IQ sweeps innermost so that every
# WIB size is measured across the whole IQ range, and the controls come
# first at each IQ so a WIB arm always has a same-IQ baseline.
arm_add() { # <rob> <name> <wib-args> <wib-col>
  local rob=$1 name=$2 args=$3 wibcol=$4
  local q sfx
  for q in $IQ_SIZES; do
    sfx=""
    [ "$NIQ" -gt 1 ] && sfx="_iq$q"
    PLAN+=("$name$sfx|$args --iq-size $q --forward-com-size $(fcs_for "$q")|$rob|$wibcol|$q")
  done
}

PLAN=()
for r in $ROB_SIZES; do
  [ "$CONTROLS" = "1" ] && arm_add "$r" "rob${r}_nowib" "--rob-size $r --lsq-size $((r / 2))" off
  for w in $WIB_SIZES; do
    [ "$WIB_GE_ROB" = "1" ] && [ "$w" -lt "$r" ] && continue
    arm_add "$r" "rob${r}_wib${w}" "--rob-size $r --wib --wib-size $w" "$w"
  done
done

# Carry rob/wib/iq alongside each test instead of parsing them back out
# of the arm name later, which an added dimension would have broken.
TNUM=(); TARM=(); TBENCH=(); TARGS=(); TROB=(); TWIB=(); TIQ=()
n=0
for p in "${PLAN[@]}"; do
  p_arm=${p%%|*};    rest=${p#*|}
  p_args=${rest%%|*}; rest=${rest#*|}
  p_rob=${rest%%|*};  rest=${rest#*|}
  p_wib=${rest%%|*};  p_iq=${rest#*|}
  for b in $BENCHES; do
    n=$((n + 1))
    TNUM+=("$n"); TARM+=("$p_arm"); TBENCH+=("$b"); TARGS+=("$p_args")
    TROB+=("$p_rob"); TWIB+=("$p_wib"); TIQ+=("$p_iq")
  done
done
#////
TOTAL=$n
[ "$END_AT" = "0" ] && END_AT=$TOTAL

: > "$OUT/plan.txt"
#////
SELECTED=0
for i in $(seq 0 $((TOTAL - 1))); do
  t=${TNUM[$i]}
  tag=run
  { [ "$t" -lt "$START_AT" ] || [ "$t" -gt "$END_AT" ]; } && tag=skip
  [ -n "$ONLY" ] && ! in_spec "$t" "$ONLY" && tag=skip
  [ -n "$SKIP" ] && in_spec "$t" "$SKIP" && tag=skip
  [ "$tag" = run ] && SELECTED=$((SELECTED + 1))
  printf '%3d  %-4s %-18s %-12s %s\n' "$t" "$tag" "${TARM[$i]}" "${TBENCH[$i]}" "${TARGS[$i]}" >> "$OUT/plan.txt"
done
#////

say "arms       ${#PLAN[@]}"
#////
say "iq sizes   $IQ_SIZES"
say "fcs        $( [ "$FCS" = "0" ] && printf auto || printf %s "$FCS" )"
#////
say "tests      $TOTAL  (running $START_AT..$END_AT)"
#////
say "selected   $SELECTED$( [ -n "$ONLY" ] && printf '  only=%s' "$ONLY" )$( [ -n "$SKIP" ] && printf '  skip=%s' "$SKIP" )"
#////
say "jobs       $JOBS$( [ "$JOBS" != "$JOBS_WANTED" ] && printf ' (capped from %s to fit memory)' "$JOBS_WANTED" )"
say "plan       $OUT/plan.txt"
say "=============================================================="

#////
# A benchmark that is not here makes the spec config fall back to an
# scp from eceprog, which prompts for a password and hangs the sweep.
# Find that out now instead.
if [ "$BENCH_CHECK" = "1" ]; then
  MISSING=""
  for b in $BENCHES; do
    found=0
    for cand in "$BENCH_DIR"/SPEC_2017/*."$b"/run/*/; do
      [ -d "$cand" ] || continue
      set -- "$cand"*_base.*
      [ -f "$1" ] && found=1 && break
    done
    [ "$found" = "1" ] || MISSING="$MISSING $b"
  done
  if [ -n "$MISSING" ]; then
    die "no benchmark binary under $BENCH_DIR for:$MISSING
Run ./bench_copy.sh on eceprog, commit what it writes, and pull it here.
BENCH_CHECK=0 starts anyway, but a missing benchmark will stall the run
on a password prompt."
  fi
  say "benches    $GEM5_BENCHES  (all $(printf '%s' "$BENCHES" | wc -w) present)"
fi
#////

if [ "$DRY_RUN" = "1" ]; then tee -a "$LOG" < "$OUT/plan.txt"; exit 0; fi

if [ "$BUILD" = "1" ]; then
  command -v scons >/dev/null || die "scons not on PATH. Run this where gem5 builds, or use BUILD=0."
  #////
  SCONS_ARGS=(build/ECE565-X86/gem5.opt -j"$NPROC")
  if [ "$MOLD" = "1" ] && command -v mold >/dev/null; then
    SCONS_ARGS+=(--linker=mold USE_HDF5=0)
  fi
  say "[build] scons ${SCONS_ARGS[*]}  -> $OUT/build.log"
  if ! scons "${SCONS_ARGS[@]}" > "$OUT/build.log" 2>&1; then
  #////
    say ""
    say "---- build.log (last 60 lines) -------------------------------"
    tail -60 "$OUT/build.log" | tee -a "$LOG"
    say "--------------------------------------------------------------"
    die "BUILD FAILED. Nothing was run. Full output: $OUT/build.log"
  fi
  say "[build] ok  (see $OUT/build.log)"
fi
[ -x "$GEM5" ] || die "$GEM5 missing or not executable."
say "[gem5]  $GEM5"

PIDS=(); PSLOT=(); PCORE=()
FAILED=0; FAIL_TEST=""; FAIL_DIR=""; FAIL_RC=""

dump_failure() {
  local i=$1 rc=$2 f
  local d=$OUT/${TARM[$i]}/${TBENCH[$i]}
  say ""
  say "=============================================================="
  say "TEST #${TNUM[$i]} FAILED  exit $rc"
  say "  arm    ${TARM[$i]}"
  say "  bench  ${TBENCH[$i]}"
  say "  args   ${TARGS[$i]}"
  say "  dir    $d"
  for f in run.log simerr simout; do
    [ -s "$d/$f" ] || continue
    say ""
    say "---- $f (last 40 lines) --------------------------------------"
    tail -40 "$d/$f" | tee -a "$LOG"
  done
  say "=============================================================="
  say "Resume after fixing:   START_AT=${TNUM[$i]} BUILD=0 $0 $LABEL"
  say "Re-run just this test: ONLY=${TNUM[$i]} BUILD=0 $0 $LABEL"
}

rss_of() {
  local kb
  kb=$(cat "$1/rss_kb" 2>/dev/null)
  case ${kb:-x} in
    *[!0-9]*) printf '?' ;;
    *) printf '%sMB' "$((kb / 1024))" ;;
  esac
}

ipc_of() {
  awk '$1 ~ /\.ipc$/ { v = $2 } END { print (v == "" ? "?" : v) }' "$1" 2>/dev/null
}

pick_core() {
  local c j used
  for c in $(seq 0 $((NPROC - 1))); do
    used=0
    for j in "${!PIDS[@]}"; do
      [ -n "${PIDS[$j]}" ] && [ "${PCORE[$j]:-}" = "$c" ] && used=1
    done
    [ "$used" = "0" ] && { printf '%s' "$c"; return; }
  done
  printf '0'
}

reap() {
  local j p rc i d
  for j in "${!PIDS[@]}"; do
    p=${PIDS[$j]}
    [ -z "$p" ] && continue
    i=${PSLOT[$j]}
    d=$OUT/${TARM[$i]}/${TBENCH[$i]}
    [ -f "$d/exit_code" ] || continue
    wait "$p" 2>/dev/null
    rc=$(cat "$d/exit_code")
    PIDS[$j]=""
    if [ "$rc" = "0" ]; then
      say "[ok  ] #${TNUM[$i]} ${TARM[$i]}/${TBENCH[$i]}  ipc=$(ipc_of "$d/stats.txt")  peakRSS=$(rss_of "$d")"
    else
      FAILED=1; FAIL_TEST=${TNUM[$i]}; FAIL_RC=$rc; FAIL_DIR=$d
      dump_failure "$i" "$rc"
      [ "$KEEP_GOING" = "1" ] || return 1
    fi
  done
  return 0
}

active() { local c=0 p; for p in "${PIDS[@]}"; do [ -n "$p" ] && c=$((c + 1)); done; printf '%s' "$c"; }

launched=0; skipped=0; ok=0
for i in $(seq 0 $((TOTAL - 1))); do
  t=${TNUM[$i]}
  [ "$t" -lt "$START_AT" ] && continue
  [ "$t" -gt "$END_AT" ] && continue
  #////
  if [ -n "$ONLY" ] && ! in_spec "$t" "$ONLY"; then continue; fi
  if [ -n "$SKIP" ] && in_spec "$t" "$SKIP"; then
    say "[skip] #$t ${TARM[$i]}/${TBENCH[$i]} excluded by SKIP=$SKIP"
    skipped=$((skipped + 1)); continue
  fi
  #////
  d=$OUT/${TARM[$i]}/${TBENCH[$i]}
  if [ "$SKIP_DONE" = "1" ] && [ -s "$d/stats.txt" ] && [ "$(cat "$d/exit_code" 2>/dev/null)" = "0" ]; then
    say "[skip] #$t ${TARM[$i]}/${TBENCH[$i]} already done"
    skipped=$((skipped + 1)); continue
  fi
  while [ "$(active)" -ge "$JOBS" ]; do
    reap || break 2
    sleep 2
  done
  if [ "$FAILED" = "1" ] && [ "$KEEP_GOING" != "1" ]; then break; fi
  mkdir -p "$d"; rm -f "$d/exit_code" "$d/rss_kb"
  CORE=$(pick_core)
  PRE=()
  if [ "$PIN" = "1" ] && command -v taskset >/dev/null; then
    PRE=(taskset -c "$CORE")
  fi
  set -- "${PRE[@]+${PRE[@]}}" "$GEM5" -re --outdir="$d" "$CONFIG" \
    --cpu-type=O3CPU -b "${TBENCH[$i]}" \
    --caches --l2cache "${FF_ARGS[@]+${FF_ARGS[@]}}" ${TARGS[$i]} \
    "${MEM_ARGS[@]+${MEM_ARGS[@]}}" "${EXTRA[@]+${EXTRA[@]}}"
  printf '%s\n' "$*" > "$d/cmd.txt"
  say "[run ] #$t/$TOTAL ${TARM[$i]}/${TBENCH[$i]}  core=$( [ -n "${PRE[*]}" ] && echo "$CORE" || echo any )  $(date '+%T')"
  (
    "$@" > "$d/run.log" 2>&1 &
    gp=$!
    m=0
    while :; do
      st=$(awk '/^State:/ { print $2 }' /proc/$gp/status 2>/dev/null)
      [ -z "$st" ] && break
      [ "$st" = "Z" ] && break
      v=$(awk '/^VmHWM:/ { print $2 }' /proc/$gp/status 2>/dev/null)
      [ -n "$v" ] && [ "$v" -gt "$m" ] && m=$v
      sleep 2
    done
    wait $gp; rc=$?
    echo "$m" > "$d/rss_kb"
    echo $rc > "$d/exit_code"
  ) &
  PIDS+=("$!"); PSLOT+=("$i"); PCORE+=("$CORE")
  launched=$((launched + 1))
done

while [ "$(active)" -gt 0 ]; do
  reap || break
  sleep 2
done
reap
wait 2>/dev/null

for i in $(seq 0 $((TOTAL - 1))); do
  [ "$(cat "$OUT/${TARM[$i]}/${TBENCH[$i]}/exit_code" 2>/dev/null)" = "0" ] && ok=$((ok + 1))
done

CSV=$OUT/summary.csv
#////
printf 'test,arm,rob,wib,iq,bench,exit,ipc,cpi,cycles,committed_insts,sim_seconds,host_inst_rate,peak_rss_mb,load_misses,insts_moved,insts_reinserted\n' > "$CSV"
#////
for i in $(seq 0 $((TOTAL - 1))); do
  arm=${TARM[$i]}; d=$OUT/$arm/${TBENCH[$i]}; s=$d/stats.txt
  [ -s "$s" ] || continue
#////
  # rob/wib/iq come from the plan arrays, not from the arm name.
  rob=${TROB[$i]}; wib=${TWIB[$i]}; iq=${TIQ[$i]}
#////
  pick() {
    awk -v leaf="$1" '
      $1 == "system.switch_cpus." leaf { v = $2 }
      $1 == "system.cpu." leaf && v == "" { c = $2 }
      END { print (v != "" ? v : (c != "" ? c : "")) }' "$s"
  }
  printf '%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s\n' \
    "${TNUM[$i]}" "$arm" "$rob" "$wib" "$iq" "${TBENCH[$i]}" \
    "$(cat "$d/exit_code" 2>/dev/null)" \
    "$(pick ipc)" "$(pick cpi)" "$(pick numCycles)" "$(pick committedInsts)" \
    "$(awk '$1 == "simSeconds" { print $2; exit }' "$s")" \
    "$(awk '$1 == "hostInstRate" { print $2; exit }' "$s")" \
    "$(cat "$d/rss_kb" 2>/dev/null | awk '{ print int($1 / 1024) }')" \
    "$(pick wib.loadMisses)" "$(pick wib.instsMoved)" "$(pick wib.instsReinserted)" >> "$CSV"
done

say ""
say "=============================================================="
say "finished   $(date '+%F %T')"
say "launched   $launched   skipped $skipped   complete $ok/$TOTAL"
say "summary    $CSV"
say "log        $LOG"
if [ "$FAILED" = "1" ]; then
  say "STOPPED at test #$FAIL_TEST (exit $FAIL_RC) - see $FAIL_DIR"
  say "=============================================================="
  exit 1
fi
say "=============================================================="
column -s, -t < "$CSV" 2>/dev/null | tee -a "$LOG" || cat "$CSV"
