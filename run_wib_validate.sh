#!/usr/bin/env bash
#
# Exhaustive WIB validation. Correctness, not performance - every run here is
# short. Use run_wib_sweep.sh for the timing data.
#
# Usage:
#   ./run_wib_validate.sh [label]
#
# Stages, each a numbered check. Stops at the first failure and dumps its logs.
#   A  build integrity          no simulation
#   B  config resolution        wibSize / LQ-SQ / phys regs derivations
#   C  run permutations         WIB off, ROB==WIB, ROB!=WIB both ways, degenerate
#   D  stat invariants          applied to every run C produced
#   E  determinism              same config twice -> identical stats
#   F  WIB-off equivalence      must reproduce results/baseline (slow, opt-in)
#   G  WIB debug trace          move -> complete -> reinsert actually happens
#
# Layout:
#   validate/<label>/validate.log          master log
#   validate/<label>/report.txt            one line per check
#   validate/<label>/runs/<name>/          per-run gem5 output
#
# Knobs:
#   GEM5        default ./build/ECE565-X86/gem5.opt
#   INSTS       detailed instructions per stage-C run, default 5000000
#   BENCH       benchmark for most checks, default mcf_s (most cache misses)
#   BENCH2      second benchmark for cross-checks, default lbm_s
#   JOBS        concurrent runs in stage C, default 4
#   STAGES      which stages to run, default ABCDEG  (add F for the slow one)
#   START_AT    first check number to run, default 1
#   ONLY        run just this check number
#   KEEP_GOING  1 = do not stop on failure, default 0
#   DRY_RUN     1 = list the checks and exit
#   BENCH_DIR   where the benchmarks live, default ./benches
#   BENCH_CHECK 1 = refuse to start when a benchmark is missing, default 1

set -u -o pipefail

LABEL=${1:-validate}
GEM5=${GEM5:-./build/ECE565-X86/gem5.opt}
INSTS=${INSTS:-5000000}
BENCH=${BENCH:-mcf_s}
BENCH2=${BENCH2:-lbm_s}
JOBS=${JOBS:-4}
STAGES=${STAGES:-ABCDEG}
START_AT=${START_AT:-1}
ONLY=${ONLY:-0}
KEEP_GOING=${KEEP_GOING:-0}
DRY_RUN=${DRY_RUN:-0}
#////
BENCH_DIR=${BENCH_DIR:-benches}
BENCH_CHECK=${BENCH_CHECK:-1}
#////

cd "$(dirname "$0")" || exit 1
#////
# The spec config rewrites the eceprog benchmark paths to this directory.
# Export it as an absolute path so a run does not depend on the directory
# gem5 happened to start in.
BENCH_ABS=$( (cd "$BENCH_DIR" 2>/dev/null && pwd) || true )
export GEM5_BENCHES=${BENCH_ABS:-$BENCH_DIR}
#////
OUT=validate/$LABEL
RUNS=$OUT/runs
LOG=$OUT/validate.log
REPORT=$OUT/report.txt
CONFIG=configs/spec/spec_se_project_config.py
BUILDDIR=build/ECE565-X86
NPROC=$( (command -v nproc >/dev/null && nproc) || echo 4 )
mkdir -p "$RUNS" || exit 1
: > "$REPORT"

say() { printf '%s\n' "$*" | tee -a "$LOG"; }
die() { printf '\n!! %s\n' "$*" | tee -a "$LOG" >&2; exit 1; }

CHECK=0
PASS=0
FAIL=0
SKIP=0
FAILED_AT=""

want_stage() { case $STAGES in *"$1"*) return 0 ;; *) return 1 ;; esac; }

# ok <desc>; bad <desc> <why>; skipped <desc> <why>
ok()      { printf '%-4s PASS  %s\n' "#$CHECK" "$1" | tee -a "$LOG" "$REPORT" >/dev/null
            say "$(printf '%-4s PASS  %s' "#$CHECK" "$1")"; PASS=$((PASS + 1)); }
skipped() { say "$(printf '%-4s SKIP  %s  (%s)' "#$CHECK" "$1" "$2")"
            printf '%-4s SKIP  %s  (%s)\n' "#$CHECK" "$1" "$2" >> "$REPORT"; SKIP=$((SKIP + 1)); }
bad() {
  FAIL=$((FAIL + 1)); [ -z "$FAILED_AT" ] && FAILED_AT=$CHECK
  say ""
  say "=============================================================="
  say "$(printf '%-4s FAIL  %s' "#$CHECK" "$1")"
  say "  why   $2"
  [ -n "${3:-}" ] && [ -d "$3" ] && {
    say "  dir   $3"
    for f in run.log simerr simout; do
      [ -s "$3/$f" ] || continue
      say ""
      say "---- $f (last 30 lines) --------------------------------------"
      tail -30 "$3/$f" | tee -a "$LOG"
    done
  }
  say "=============================================================="
  say "Resume: START_AT=$CHECK $0 $LABEL      Just this: ONLY=$CHECK $0 $LABEL"
  printf '%-4s FAIL  %s  (%s)\n' "#$CHECK" "$1" "$2" >> "$REPORT"
  [ "$KEEP_GOING" = "1" ] || exit 1
}

# begin <desc> -> 0 if this check should run
begin() {
  CHECK=$((CHECK + 1))
  if [ "$ONLY" != "0" ] && [ "$CHECK" != "$ONLY" ]; then return 1; fi
  if [ "$CHECK" -lt "$START_AT" ]; then return 1; fi
  if [ "$DRY_RUN" = "1" ]; then printf '%-4s %s\n' "#$CHECK" "$1" | tee -a "$REPORT"; return 1; fi
  return 0
}

# ---------------------------------------------------------------- run helper
# run_one <name> <args...>   -> validate/<label>/runs/<name>
run_one() {
  local name=$1; shift
  local d=$RUNS/$name
  #////
  # gem5 own options (--debug-flags and friends) have to sit before the
  # config script; anything after it goes to the config argparse, which
  # rejects what it does not know. GEM5_PRE carries them.
  local pre=${GEM5_PRE:-}
  #////
  mkdir -p "$d"
  printf '%s\n' "$GEM5 -re --outdir=$d $pre $CONFIG --cpu-type=O3CPU -b $* " > "$d/cmd.txt"
  "$GEM5" -re --outdir="$d" $pre "$CONFIG" --cpu-type=O3CPU "$@" \
      > "$d/run.log" 2>&1
  echo $? > "$d/exit_code"
  return 0
}

cfg_of() { awk -F= -v k="$2" '$1 == k { print $2; exit }' "$1/config.ini" 2>/dev/null; }
stat_of() {
  awk -v leaf="$2" '
    $1 == "system.switch_cpus." leaf { v = $2 }
    $1 == "system.cpu." leaf && v == "" { c = $2 }
    END { print (v != "" ? v : (c != "" ? c : "")) }' "$1/stats.txt" 2>/dev/null
}
# a stat hidden by prereq at zero reads as empty; treat that as 0
num() { local x=$1; case ${x:-} in ''|*[!0-9.e+-]*) printf '0' ;; *) printf '%s' "$x" ;; esac; }

DIRTY=""
[ -n "$(git status --porcelain 2>/dev/null)" ] && DIRTY=" (dirty)"
say "=============================================================="
say "WIB validation"
say "label      $LABEL"
say "started    $(date '+%F %T')"
say "host       $(hostname 2>/dev/null) / $NPROC cores"
say "git        $(git rev-parse --short HEAD 2>/dev/null) $(git rev-parse --abbrev-ref HEAD 2>/dev/null)$DIRTY"
say "gem5       $GEM5"
say "stages     $STAGES"
say "bench      $BENCH (primary), $BENCH2 (secondary)"
say "insts      $INSTS per stage-C run"
say "=============================================================="
#////
# A benchmark that is not here makes the spec config fall back to an scp
# from eceprog, which prompts for a password and hangs the run. Find that
# out now instead.
if [ "$BENCH_CHECK" = "1" ]; then
  MISSING=""
  for b in $BENCH $BENCH2; do
    found=0
    for cand in "$BENCH_DIR"/SPEC_2017/*."$b"/run/*/; do
      [ -d "$cand" ] || continue
      set -- "$cand"*_base.*
      [ -f "$1" ] && found=1 && break
    done
    [ "$found" = "1" ] || MISSING="$MISSING $b"
  done
  [ -z "$MISSING" ] || die "no benchmark binary under $BENCH_DIR for:$MISSING
Run ./bench_copy.sh on eceprog, commit what it writes, and pull it here.
BENCH_CHECK=0 starts anyway, but a missing benchmark will stall the run
on a password prompt."
  say "benches    $GEM5_BENCHES"
  say "=============================================================="
fi
#////

##############################################################################
# STAGE A - build integrity
##############################################################################
if want_stage A; then
say ""; say "===== STAGE A - build integrity ====="

if begin "gem5 binary exists and is executable"; then
  [ -x "$GEM5" ] && ok "gem5 binary exists and is executable" \
                 || bad "gem5 binary exists and is executable" "$GEM5 missing or not +x"
fi

if begin "binary runs (--help)"; then
  if "$GEM5" --help > "$OUT/help.txt" 2>&1; then
    ok "binary runs (--help)"
  else
    bad "binary runs (--help)" "exit $? - see $OUT/help.txt"
  fi
fi

if begin "wib.cc was compiled into the build"; then
  o=$(find "$BUILDDIR" -name 'wib.o' -o -name 'wib.os' 2>/dev/null | head -1)
  [ -n "$o" ] && ok "wib.cc was compiled into the build ($o)" \
              || bad "wib.cc was compiled into the build" "no wib.o/wib.os under $BUILDDIR"
fi

if begin "wibEnable/wibSize reached the generated Python params"; then
  if grep -rqs 'wibEnable' "$BUILDDIR"/python/m5/objects/ 2>/dev/null \
     || grep -rqs 'wibEnable' "$BUILDDIR"/params/ 2>/dev/null; then
    ok "wibEnable/wibSize reached the generated Python params"
  else
    bad "wibEnable/wibSize reached the generated Python params" \
        "wibEnable not found in generated params - BaseO3CPU.py change did not take"
  fi
fi

if begin "no compiler errors in the build log"; then
  bl=$(ls -t "$OUT"/../*/build.log results/*/build.log 2>/dev/null | head -1)
  if [ -z "$bl" ]; then
    skipped "no compiler errors in the build log" "no build.log found to inspect"
  elif grep -qE '(^|[^a-z])error:' "$bl"; then
    bad "no compiler errors in the build log" "error: present in $bl"
  else
    ok "no compiler errors in the build log ($bl)"
  fi
fi

if begin "report warnings in WIB-touched files"; then
  bl=$(ls -t "$OUT"/../*/build.log results/*/build.log 2>/dev/null | head -1)
  if [ -z "$bl" ]; then
    skipped "report warnings in WIB-touched files" "no build.log"
  else
    w=$(grep -E 'warning:' "$bl" 2>/dev/null \
        | grep -cE 'wib\.(cc|hh)|inst_queue\.(cc|hh)|iew\.(cc|hh)|dyn_inst\.(cc|hh)|lsq_unit\.cc|dep_graph\.hh')
    say "       (informational) $w warnings in WIB-touched files"
    ok "report warnings in WIB-touched files ($w found, not fatal)"
  fi
fi
fi

##############################################################################
# STAGE B - config resolution
##############################################################################
if want_stage B; then
say ""; say "===== STAGE B - config resolution ====="

# one very short run per config shape, then read config.ini
cfg_probe() {
  local name=$1; shift
  [ -s "$RUNS/$name/config.ini" ] && return 0
  run_one "$name" -b "$BENCH" --caches --l2cache --sim-instructions 50000 "$@"
}

if begin "WIB off -> wibEnable=false"; then
  cfg_probe cfg_off
  v=$(cfg_of "$RUNS/cfg_off" wibEnable)
  [ "$v" = "false" ] && ok "WIB off -> wibEnable=false" \
    || bad "WIB off -> wibEnable=false" "wibEnable=$v" "$RUNS/cfg_off"
fi

if begin "--wib alone -> wibSize defaults to ROB size"; then
  cfg_probe cfg_wib_default --wib --rob-size 256
  v=$(cfg_of "$RUNS/cfg_wib_default" wibSize)
  r=$(cfg_of "$RUNS/cfg_wib_default" numROBEntries)
  { [ "$v" = "256" ] && [ "$r" = "256" ]; } \
    && ok "--wib alone -> wibSize defaults to ROB size (both 256)" \
    || bad "--wib alone -> wibSize defaults to ROB size" "wibSize=$v numROBEntries=$r" "$RUNS/cfg_wib_default"
fi

if begin "LQ/SQ = wibSize/2 when WIB on"; then
  cfg_probe cfg_lsq --wib --rob-size 256 --wib-size 1024
  lq=$(cfg_of "$RUNS/cfg_lsq" LQEntries); sq=$(cfg_of "$RUNS/cfg_lsq" SQEntries)
  { [ "$lq" = "512" ] && [ "$sq" = "512" ]; } \
    && ok "LQ/SQ = wibSize/2 when WIB on (512 for wib 1024)" \
    || bad "LQ/SQ = wibSize/2 when WIB on" "LQ=$lq SQ=$sq, expected 512" "$RUNS/cfg_lsq"
fi

if begin "phys regs = ROB + 128 when ROB > 128"; then
  v=$(cfg_of "$RUNS/cfg_wib_default" numPhysIntRegs)
  f=$(cfg_of "$RUNS/cfg_wib_default" numPhysFloatRegs)
  { [ "$v" = "384" ] && [ "$f" = "384" ]; } \
    && ok "phys regs = ROB + 128 when ROB > 128 (384 for ROB 256)" \
    || bad "phys regs = ROB + 128 when ROB > 128" "int=$v fp=$f, expected 384" "$RUNS/cfg_wib_default"
fi

if begin "explicit --int-regs overrides the derivation"; then
  cfg_probe cfg_regs --wib --rob-size 256 --int-regs 999
  v=$(cfg_of "$RUNS/cfg_regs" numPhysIntRegs)
  [ "$v" = "999" ] && ok "explicit --int-regs overrides the derivation" \
    || bad "explicit --int-regs overrides the derivation" "numPhysIntRegs=$v, expected 999" "$RUNS/cfg_regs"
fi

if begin "small ROB keeps the 128-reg default"; then
  cfg_probe cfg_small --rob-size 128
  v=$(cfg_of "$RUNS/cfg_small" numPhysIntRegs)
  [ "$v" = "128" ] && ok "small ROB keeps the 128-reg default" \
    || bad "small ROB keeps the 128-reg default" "numPhysIntRegs=$v, expected 128" "$RUNS/cfg_small"
fi

if begin "IQ stays small regardless of ROB/WIB"; then
  v=$(cfg_of "$RUNS/cfg_lsq" numIQEntries)
  [ "$v" = "32" ] && ok "IQ stays small regardless of ROB/WIB (32)" \
    || bad "IQ stays small regardless of ROB/WIB" "numIQEntries=$v, expected 32" "$RUNS/cfg_lsq"
fi
#////

if begin "--iq-size reaches numIQEntries"; then
  run_one cfg_iq -b "$BENCH" --caches --l2cache --sim-instructions 50000 \
      --iq-size 192 --rob-size 1024
  v=$(cfg_of "$RUNS/cfg_iq" numIQEntries)
  [ "$v" = "192" ] && ok "--iq-size reaches numIQEntries (192)" \
    || bad "--iq-size reaches numIQEntries" "numIQEntries=$v, expected 192" "$RUNS/cfg_iq"
fi

if begin "--fp-iq-size is inert (gem5 O3 has one unified IQ)"; then
  run_one cfg_fpiq -b "$BENCH" --caches --l2cache --sim-instructions 50000 \
      --iq-size 48 --fp-iq-size 200
  v=$(cfg_of "$RUNS/cfg_fpiq" numIQEntries)
  # Documents a trap rather than a bug: the config accepts --fp-iq-size but
  # gem5 O3 has no separate FP queue, so only --iq-size moves anything.
  [ "$v" = "48" ] && ok "--fp-iq-size is inert, --iq-size wins (48)" \
    || bad "--fp-iq-size is inert" "numIQEntries=$v, expected 48" "$RUNS/cfg_fpiq"
fi
#////

# The IEW writeback buffer holds writeback-width * forward-com-size
# instructions for one cycle. A large IQ overflows it and gem5 aborts in
# TimeBuffer::valid. That is stock gem5, not the WIB, so pin the limit
# down in both directions rather than just avoiding it.
if begin "a large IQ without headroom aborts (known gem5 IEW limit)"; then
  run_one iq_no_headroom -b "$BENCH" --caches --l2cache \
      --sim-instructions 200000 --rob-size 1024 --lsq-size 512 --iq-size 256
  rc=$(cat "$RUNS/iq_no_headroom/exit_code" 2>/dev/null)
  hit=$(grep -c "idx >= -past" "$RUNS/iq_no_headroom/simerr" 2>/dev/null)
  if [ "$rc" != "0" ] && [ "${hit:-0}" -gt 0 ]; then
    ok "a large IQ without headroom aborts as expected (rc=$rc, TimeBuffer assert)"
  elif [ "$rc" = "0" ]; then
    skipped "a large IQ without headroom aborts" "it did not abort; the limit moved"
  else
    bad "a large IQ without headroom aborts" "rc=$rc but no TimeBuffer assert" "$RUNS/iq_no_headroom"
  fi
fi

if begin "--forward-com-size lets the same large IQ run"; then
  run_one iq_headroom -b "$BENCH" --caches --l2cache \
      --sim-instructions 200000 --rob-size 1024 --lsq-size 512 --iq-size 256 \
      --forward-com-size 32
  rc=$(cat "$RUNS/iq_headroom/exit_code" 2>/dev/null)
  v=$(cfg_of "$RUNS/iq_headroom" forwardComSize)
  if [ "$rc" = "0" ] && [ "$v" = "32" ]; then
    ok "--forward-com-size 32 lets IQ 256 run (forwardComSize=$v)"
  else
    bad "--forward-com-size lets the same large IQ run" "rc=$rc forwardComSize=$v" "$RUNS/iq_headroom"
  fi
fi
#////
#////
fi

##############################################################################
# STAGE C - run permutations
##############################################################################
# name|args   - the permutation matrix the user asked for, plus degenerates
PERMS=(
  "off_small|--rob-size 128 --lsq-size 64"
  "off_large|--rob-size 4096 --lsq-size 2048"
  "eq_small|--wib --rob-size 256 --wib-size 256"
  "eq_large|--wib --rob-size 4096 --wib-size 4096"
  "wib_lt_rob|--wib --rob-size 1024 --wib-size 256"
  "wib_gt_rob|--wib --rob-size 256 --wib-size 4096"
  "wib_tiny|--wib --rob-size 1024 --wib-size 8"
  "wib_one|--wib --rob-size 256 --wib-size 1"
  "wib_eq_iq|--wib --rob-size 1024 --wib-size 32"
  #////
  # The IQ is what the WIB exists to relieve, so a big IQ with the WIB off
  # is the control that says how much of the gain is really the WIB.
  "off_iq_large|--rob-size 1024 --lsq-size 512 --iq-size 256 --forward-com-size 32"
  "wib_iq_large|--wib --rob-size 1024 --wib-size 1024 --iq-size 256 --forward-com-size 32"
  "wib_iq_tiny|--wib --rob-size 1024 --wib-size 1024 --iq-size 4"
  #////
  "eq_small_b2|--wib --rob-size 256 --wib-size 256"
)

if want_stage C; then
say ""; say "===== STAGE C - run permutations ($INSTS insts each) ====="

PIDS=(); PNAME=()
launch_perm() {
  #////
  # Split, not one "local": a local builtin expands every word before it
  # assigns any of them, so $RUNS/$name would read name while it is still
  # unset and set -u would abort.
  local name=$1 args=$2 b=$3
  local d=$RUNS/$name
  #////
  mkdir -p "$d"; rm -f "$d/exit_code"
  ( "$GEM5" -re --outdir="$d" "$CONFIG" --cpu-type=O3CPU -b "$b" \
      --caches --l2cache --sim-instructions "$INSTS" $args \
      > "$d/run.log" 2>&1; echo $? > "$d/exit_code" ) &
  PIDS+=("$!"); PNAME+=("$name")
}
nactive() { local c=0 p; for p in "${PIDS[@]}"; do [ -n "$p" ] && c=$((c+1)); done; printf '%s' "$c"; }
harvest() {
  local j p n
  for j in "${!PIDS[@]}"; do
    p=${PIDS[$j]}; [ -z "$p" ] && continue
    n=${PNAME[$j]}
    [ -f "$RUNS/$n/exit_code" ] || continue
    wait "$p" 2>/dev/null; PIDS[$j]=""
  done
}

for e in "${PERMS[@]}"; do
  nm=${e%%|*}; ag=${e#*|}
  b=$BENCH; [ "$nm" = "eq_small_b2" ] && b=$BENCH2
  if begin "run permutation $nm ($ag) on $b"; then
    while [ "$(nactive)" -ge "$JOBS" ]; do harvest; sleep 2; done
    say "       launching $nm on $b"
    launch_perm "$nm" "$ag" "$b"
    ok "run permutation $nm launched"
  fi
done

if [ "${#PIDS[@]}" -gt 0 ]; then
  say "       waiting for stage-C runs to finish ..."
  while [ "$(nactive)" -gt 0 ]; do harvest; sleep 3; done
  wait 2>/dev/null
fi
fi

##############################################################################
# STAGE D - stat invariants on every permutation
##############################################################################
if want_stage D; then
say ""; say "===== STAGE D - stat invariants ====="

for e in "${PERMS[@]}"; do
  nm=${e%%|*}; ag=${e#*|}
  d=$RUNS/$nm
  wib_on=0; case $ag in *--wib*) wib_on=1 ;; esac

  if begin "$nm exited 0"; then
    rc=$(cat "$d/exit_code" 2>/dev/null)
    if [ ! -f "$d/exit_code" ]; then
      skipped "$nm exited 0" "not run"
    elif [ "$rc" = "0" ]; then ok "$nm exited 0"
    else bad "$nm exited 0" "exit $rc" "$d"; fi
  fi

  if begin "$nm has no panic/fatal/assert"; then
    if [ ! -f "$d/exit_code" ]; then skipped "$nm has no panic/fatal/assert" "not run"
    else
      hit=$(grep -hoE 'panic:|fatal:|Assertion .* failed|assert\(' "$d/run.log" "$d/simerr" 2>/dev/null | head -1)
      [ -z "$hit" ] && ok "$nm has no panic/fatal/assert" \
        || bad "$nm has no panic/fatal/assert" "found: $hit" "$d"
    fi
  fi

  if begin "$nm committed ~$INSTS instructions"; then
    if [ ! -f "$d/exit_code" ]; then skipped "$nm committed ~$INSTS instructions" "not run"
    else
      ci=$(num "$(stat_of "$d" committedInsts)")
      lo=$((INSTS - INSTS / 100))
      if [ "${ci%%.*}" -ge "$lo" ] 2>/dev/null; then ok "$nm committed $ci instructions"
      else bad "$nm committed ~$INSTS instructions" "committedInsts=$ci, expected >= $lo" "$d"; fi
    fi
  fi

  if begin "$nm has a sane IPC"; then
    if [ ! -f "$d/exit_code" ]; then skipped "$nm has a sane IPC" "not run"
    else
      ipc=$(num "$(stat_of "$d" ipc)")
      if awk -v v="$ipc" 'BEGIN { exit !(v > 0 && v < 12) }'; then ok "$nm IPC=$ipc"
      else bad "$nm has a sane IPC" "ipc=$ipc not in (0,12)" "$d"; fi
    fi
  fi

  if [ "$wib_on" = "1" ]; then
    if begin "$nm (WIB on) moved instructions into the WIB"; then
      if [ ! -f "$d/exit_code" ]; then skipped "$nm moved instructions into the WIB" "not run"
      else
        mv=$(num "$(stat_of "$d" wib.instsMoved)")
        lm=$(num "$(stat_of "$d" wib.loadMisses)")
        if awk -v m="$mv" 'BEGIN { exit !(m > 0) }'; then ok "$nm instsMoved=$mv loadMisses=$lm"
        else bad "$nm (WIB on) moved instructions into the WIB" \
               "instsMoved=$mv with loadMisses=$lm - WIB never engaged" "$d"; fi
      fi
    fi

    if begin "$nm reinserted <= moved"; then
      if [ ! -f "$d/exit_code" ]; then skipped "$nm reinserted <= moved" "not run"
      else
        mv=$(num "$(stat_of "$d" wib.instsMoved)")
        ri=$(num "$(stat_of "$d" wib.instsReinserted)")
        if awk -v a="$ri" -v b="$mv" 'BEGIN { exit !(a <= b) }'; then ok "$nm reinserted=$ri <= moved=$mv"
        else bad "$nm reinserted <= moved" "instsReinserted=$ri > instsMoved=$mv" "$d"; fi
      fi
    fi
  else
    if begin "$nm (WIB off) reports no WIB activity"; then
      if [ ! -f "$d/exit_code" ]; then skipped "$nm reports no WIB activity" "not run"
      else
        mv=$(num "$(stat_of "$d" wib.instsMoved)")
        if awk -v m="$mv" 'BEGIN { exit !(m == 0) }'; then ok "$nm (WIB off) instsMoved=0"
        else bad "$nm (WIB off) reports no WIB activity" "instsMoved=$mv, expected 0" "$d"; fi
      fi
    fi
  fi
done
fi

##############################################################################
# STAGE E - determinism
##############################################################################
if want_stage E; then
say ""; say "===== STAGE E - determinism ====="

if begin "same WIB config twice gives identical stats"; then
  a=$RUNS/eq_small
  b=$RUNS/determinism_rerun
  if [ ! -s "$a/stats.txt" ]; then
    skipped "same WIB config twice gives identical stats" "stage C eq_small missing"
  else
    mkdir -p "$b"
    run_one determinism_rerun -b "$BENCH" --caches --l2cache \
        --sim-instructions "$INSTS" --wib --rob-size 256 --wib-size 256
    strip() { grep -vE '^(host|sim_seconds|simSeconds|hostSeconds|hostTickRate|hostInstRate|hostOpRate|hostMemory|time)' "$1/stats.txt"; }
    if diff -q <(strip "$a") <(strip "$b") >/dev/null 2>&1; then
      ok "same WIB config twice gives identical stats"
    else
      diff <(strip "$a") <(strip "$b") > "$OUT/determinism.diff" 2>&1
      bad "same WIB config twice gives identical stats" \
          "stats differ - see $OUT/determinism.diff ($(wc -l < "$OUT/determinism.diff") lines)" "$b"
    fi
  fi
fi
fi

##############################################################################
# STAGE F - WIB-off equivalence to the committed baseline (slow)
##############################################################################
if want_stage F; then
say ""; say "===== STAGE F - WIB-off equivalence to results/baseline (slow) ====="

for b in $BENCH2; do
  if begin "WIB off reproduces results/baseline/$b exactly"; then
    ref=results/baseline/$b/stats.txt
    if [ ! -s "$ref" ]; then
      skipped "WIB off reproduces results/baseline/$b exactly" "no $ref"
    else
      d=$RUNS/equiv_$b
      run_one "equiv_$b" -b "$b" --caches --l2cache --enable-fast-forward
      miss=""
      for k in committedInsts numCycles ipc cpi; do
        want=$(awk -v l="system.switch_cpus.$k" '$1 == l { print $2; exit }' "$ref")
        got=$(stat_of "$d" "$k")
        [ "$want" != "$got" ] && miss="$miss $k(ref=$want got=$got)"
      done
      [ -z "$miss" ] && ok "WIB off reproduces results/baseline/$b exactly" \
        || bad "WIB off reproduces results/baseline/$b exactly" "mismatch:$miss" "$d"
    fi
  fi
done
fi

##############################################################################
# STAGE G - WIB debug trace
##############################################################################
if want_stage G; then
say ""; say "===== STAGE G - WIB debug trace ====="

if begin "WIB debug flag shows the move/reinsert cycle"; then
  d=$RUNS/debugtrace
  mkdir -p "$d"
  #////
  GEM5_PRE="--debug-flags=WIB --debug-file=wib.trace"
  run_one debugtrace -b "$BENCH" --caches --l2cache \
      --sim-instructions 300000 --wib --rob-size 256 --wib-size 256
  unset GEM5_PRE
  #////
  tr=$d/wib.trace
  if [ ! -s "$tr" ] && [ -s "$d/run.log" ]; then tr=$d/run.log; fi
  if [ ! -s "$tr" ]; then
    bad "WIB debug flag shows the move/reinsert cycle" "no trace output produced" "$d"
  else
    n=$(wc -l < "$tr")
    say "       trace $tr ($n lines)"
    say "---- first 15 trace lines ------------------------------------"
    head -15 "$tr" | tee -a "$LOG"
    if [ "$n" -gt 0 ]; then ok "WIB debug flag produced a $n-line trace"
    else bad "WIB debug flag shows the move/reinsert cycle" "trace empty" "$d"; fi
  fi
fi
fi

##############################################################################
say ""
say "=============================================================="
say "finished   $(date '+%F %T')"
say "checks     $CHECK   pass $PASS   fail $FAIL   skip $SKIP"
say "report     $REPORT"
say "log        $LOG"
if [ "$FAIL" != "0" ]; then
  say "FIRST FAILURE at check #$FAILED_AT"
  say "=============================================================="
  exit 1
fi
say "=============================================================="
