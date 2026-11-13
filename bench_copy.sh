#!/usr/bin/env bash
# Copy the SPEC files the WIB sweep needs out of the shared course
# directories on eceprog into ./benches, so the same tree can be committed
# and then used on a machine that has no eceprog access.
#
# Run this ON eceprog, from the root of this repo:
#
#   ./bench_copy.sh            report sizes, then copy into ./benches
#   ./bench_copy.sh size       report sizes only, copy nothing
#   ./bench_copy.sh tar        write benches.tar.gz instead, to scp down
#
# Knobs (environment):
#   BENCHES   default "603.bwaves_s 605.mcf_s 619.lbm_s 644.nab_s
#             648.exchange2_s" -- the five the sweep runs
#   SRC       SPEC 2017 benchspec/CPU directory on eceprog
#   RUNDIR    per-benchmark run directory under each benchmark
#   DEST      default ./benches/SPEC_2017
#   MAXFILE   per-file byte limit that aborts a git-bound copy; GitHub
#             hard-rejects any blob over 100 MB. 0 disables the check.
#   FORCE     1 = copy even when a file is over MAXFILE

set -u

BENCHES=${BENCHES:-"603.bwaves_s 605.mcf_s 619.lbm_s 644.nab_s 648.exchange2_s"}
SRC=${SRC:-/home/yara/mithuna2/green456/benchmark_sources/SPEC-OSG-2021/SPEC_2017/benchspec/CPU}
RUNDIR=${RUNDIR:-run/run_base_refspeed_spectre_safebet-m64.0000}
DEST=${DEST:-./benches/SPEC_2017}
MAXFILE=${MAXFILE:-104857600}
FORCE=${FORCE:-0}

MODE=${1:-copy}

say() { printf '%s\n' "$*"; }
die() { printf 'bench_copy: %s\n' "$*" >&2; exit 1; }
hum() { numfmt --to=iec-i --suffix=B "$1" 2>/dev/null || printf '%sB' "$1"; }

case $MODE in
  copy|size|tar) ;;
  *) die "unknown mode '$MODE' (want copy, size or tar)" ;;
esac

[ -d "$SRC" ] || die "SRC does not exist: $SRC
Are you on eceprog? Override with SRC=/path/to/benchspec/CPU"

# ---------------------------------------------------------------- survey

say "source  $SRC"
say "run dir $RUNDIR"
say ""
printf '%-18s %12s %10s  %s\n' BENCHMARK SIZE FILES STATUS

TOTAL=0
MISSING=0
# Plain strings, not arrays: eceprog runs bash 4.2, where "set -u" errors
# on an empty array expansion. Benchmark names never contain spaces.
FOUND=""
NFOUND=0
for b in $BENCHES; do
  d=$SRC/$b/$RUNDIR
  if [ ! -d "$d" ]; then
    printf '%-18s %12s %10s  %s\n' "$b" - - "MISSING $d"
    MISSING=$((MISSING + 1))
    continue
  fi
  sz=$(du -sb "$d" 2>/dev/null | awk '{print $1}')
  nf=$(find "$d" -type f 2>/dev/null | wc -l)
  TOTAL=$((TOTAL + ${sz:-0}))
  FOUND="$FOUND $b"
  NFOUND=$((NFOUND + 1))
  printf '%-18s %12s %10s  %s\n' "$b" "$(hum "${sz:-0}")" "$nf" ok
done

say ""
say "total   $(hum "$TOTAL") across $NFOUND benchmark(s)"
[ "$MISSING" -gt 0 ] && say "WARNING $MISSING benchmark(s) missing; the sweep needs all five"
[ "$NFOUND" -gt 0 ] || die "nothing to copy"

# Largest files, so an oversized blob is visible before it is committed.
say ""
say "largest files:"
for b in $FOUND; do
  find "$SRC/$b/$RUNDIR" -type f -printf '%s\t%p\n' 2>/dev/null
done | sort -rn | head -8 | while IFS=$'\t' read -r s p; do
  printf '  %10s  %s\n' "$(hum "$s")" "${p#"$SRC"/}"
done

OVER=0
if [ "$MAXFILE" -gt 0 ]; then
  for b in $FOUND; do
    OVER=$((OVER + $(find "$SRC/$b/$RUNDIR" -type f -size +"$MAXFILE"c 2>/dev/null | wc -l)))
  done
fi

if [ "$MODE" = size ]; then
  say ""
  say "size mode: nothing copied"
  [ "$OVER" -gt 0 ] && say "$OVER file(s) exceed $(hum "$MAXFILE") and cannot go to GitHub"
  exit 0
fi

# ------------------------------------------------------------------- tar

if [ "$MODE" = tar ]; then
  OUT=${OUT:-benches.tar.gz}
  say ""
  say "[tar ] $OUT"
  PATHS=""
  for b in $FOUND; do PATHS="$PATHS $b/$RUNDIR"; done
  tar czf "$OUT" -C "$SRC" $PATHS || die "tar failed"
  say "[tar ] wrote $OUT ($(hum "$(stat -c %s "$OUT")"))"
  say ""
  say "Then, on the machine that will run the sweep:"
  case $OUT in /*) FULL=$OUT ;; *) FULL=$PWD/$OUT ;; esac
  say "  scp ${USER:-$(id -un)}@eceprog.ecn.purdue.edu:$FULL ."
  say "  mkdir -p benches/SPEC_2017"
  say "  tar xzf $OUT -C benches/SPEC_2017"
  exit 0
fi

# ------------------------------------------------------------------ copy

if [ "$OVER" -gt 0 ] && [ "$FORCE" != 1 ]; then
  say ""
  die "$OVER file(s) exceed $(hum "$MAXFILE"), so this tree cannot be pushed
to GitHub. Use './bench_copy.sh tar' and scp the archive instead, or set
FORCE=1 to copy anyway (a push will then be rejected)."
fi

say ""
for b in $FOUND; do
  s=$SRC/$b/$RUNDIR
  d=$DEST/$b/$RUNDIR
  say "[copy] $b -> $d"
  mkdir -p "$d" || die "cannot create $d"
  if command -v rsync >/dev/null; then
    rsync -a "$s/" "$d/" || die "rsync failed for $b"
  else
    cp -a "$s/." "$d/" || die "cp failed for $b"
  fi
done

say ""
say "[done] copied into $DEST"
du -sh "$DEST" 2>/dev/null

# The executables must stay executable through git; git only records one
# bit, so set it explicitly rather than trusting the source permissions.
find "$DEST" -type f -name '*_base.spectre_safebet-m64' -exec chmod +x {} + 2>/dev/null

say ""
say "Next, to carry these over through git:"
say "  git add -f benches"
say "  git commit -m 'Add SPEC inputs for the WIB sweep'"
say "  git push"
say ""
say "and on the machine that runs the sweep, 'git pull'. The configs"
say "rewrite the eceprog paths to ./benches automatically, so no further"
say "change is needed."
