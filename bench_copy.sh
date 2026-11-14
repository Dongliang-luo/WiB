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
#   ./bench_copy.sh verify     copy nothing; compare an existing ./benches
#                              against the source and name what is missing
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
#   ALLOW_PARTIAL  1 = exit 0 even when files could not be copied.
#                  The default is to exit non-zero and name them: a
#                  partial copy is how 644.nab_s arrived without
#                  3j1n/3j1n.prm, which does not fail the benchmark
#                  loudly. gem5 runs past the fast-forward and then
#                  spins on the error path, holding a job slot for
#                  hours without ever failing.

set -u

BENCHES=${BENCHES:-"603.bwaves_s 605.mcf_s 619.lbm_s 644.nab_s 648.exchange2_s"}
SRC=${SRC:-/home/yara/mithuna2/green456/benchmark_sources/SPEC-OSG-2021/SPEC_2017/benchspec/CPU}
RUNDIR=${RUNDIR:-run/run_base_refspeed_spectre_safebet-m64.0000}
DEST=${DEST:-./benches/SPEC_2017}
MAXFILE=${MAXFILE:-104857600}
FORCE=${FORCE:-0}
ALLOW_PARTIAL=${ALLOW_PARTIAL:-0}

MODE=${1:-copy}

say() { printf '%s\n' "$*"; }
die() { printf 'bench_copy: %s\n' "$*" >&2; exit 1; }
hum() { numfmt --to=iec-i --suffix=B "$1" 2>/dev/null || printf '%sB' "$1"; }

case $MODE in
  copy|size|tar|verify) ;;
  *) die "unknown mode '$MODE' (want copy, size, tar or verify)" ;;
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
# Every path that is missing, short or unreadable, named in the summary.
PROBLEMS=""
NBAD=0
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
  # tar exits 2 when it cannot read a file but still archives the rest, so
  # only a missing archive counts as a real failure here.
  tar czf "$OUT" -C "$SRC" $PATHS || say "[tar ] some files were unreadable and were left out"
  [ -s "$OUT" ] || die "tar produced nothing"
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

if [ "$MODE" != verify ] && [ "$OVER" -gt 0 ] && [ "$FORCE" != 1 ]; then
  say ""
  die "$OVER file(s) exceed $(hum "$MAXFILE"), so this tree cannot be pushed
to GitHub. Use './bench_copy.sh tar' and scp the archive instead, or set
FORCE=1 to copy anyway (a push will then be rejected)."
fi

say ""
LIST=$(mktemp) || die "cannot create a temporary file"
trap 'rm -f "$LIST"' EXIT

# Compare what landed in $d against what is in $s, file by file, by
# relative path and size. A count alone cannot catch this: 644.nab_s
# copied 5 files and looked fine while 3j1n/3j1n.prm was absent.
verify_one() { # <bench> <src> <dst>
  local vb=$1 vs=$2 vd=$3 rel sz dsz nmiss=0 nshort=0
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    sz=$(stat -c %s "$vs/$rel" 2>/dev/null || echo -1)
    if [ ! -f "$vd/$rel" ]; then
      [ "$sz" = "-1" ] && continue   # unreadable, already reported
      nmiss=$((nmiss + 1))
      PROBLEMS="$PROBLEMS$vb/${rel#./}	(missing in ./benches)
"
      continue
    fi
    dsz=$(stat -c %s "$vd/$rel" 2>/dev/null || echo -2)
    if [ "$sz" != "-1" ] && [ "$sz" != "$dsz" ]; then
      nshort=$((nshort + 1))
      PROBLEMS="$PROBLEMS$vb/${rel#./}	(size $dsz, source $sz)
"
    fi
  done <<EOF
$( (cd "$vs" && find . -type f -print) 2>/dev/null )
EOF
  if [ "$nmiss" -gt 0 ] || [ "$nshort" -gt 0 ]; then
    say "[BAD ] $vb: $nmiss missing, $nshort wrong size"
    NBAD=$((NBAD + 1))
  else
    say "[ ok ] $vb: every source file present and the right size"
  fi
}

COPIED=0
FAILED=""
for b in $FOUND; do
  # Every benchmark keeps its own directory, carrying whatever files ship
  # with it, because the configs look for each one under its own name.
  s=$SRC/$b/$RUNDIR
  d=$DEST/$b/$RUNDIR
  if [ "$MODE" = verify ]; then
    say "[vrfy] $b -> $d"
  else
    say "[copy] $b -> $d"
  fi

  if [ "$MODE" != verify ] && ! mkdir -p "$d"; then
    say "[fail] $b: cannot create $d"
    FAILED="$FAILED $b"
    continue
  fi

  # Some files in the shared course directories are not readable by us
  # (pin.log, for one), and a plain recursive copy aborts on the first
  # one, losing the whole benchmark. Copy what is readable and say what
  # was left behind.
  ( cd "$s" && find . -type f -readable -print ) > "$LIST" 2>/dev/null
  nf=$(wc -l < "$LIST")

  # Name the unreadable files instead of only counting them. A count is
  # easy to read past; a path tells you which benchmark will break and
  # what to ask for.
  UNREADABLE=$( (cd "$s" && find . -type f ! -readable -print) 2>/dev/null )
  nskip=$( [ -n "$UNREADABLE" ] && printf '%s
' "$UNREADABLE" | wc -l || echo 0 )
  if [ "$nskip" -gt 0 ]; then
    say "[warn] $b: $nskip file(s) cannot be read and will be missing:"
    printf '%s
' "$UNREADABLE" | sed "s|^\./|         $b/|"
    PROBLEMS="$PROBLEMS$(printf '%s
' "$UNREADABLE" | sed "s|^\./|$b/|;s|$|	(unreadable at source)|")
"
  fi

  if [ "$MODE" = verify ]; then
    COPIED=$((COPIED + 1))
    verify_one "$b" "$s" "$d"
    continue
  fi

  rc=0
  if command -v rsync >/dev/null; then
    rsync -rlptD --files-from="$LIST" "$s/" "$d/" || rc=$?
  else
    ( cd "$s" && xargs -a "$LIST" -d '
' -r cp -p --parents -t "$d" ) || rc=$?
  fi

  if [ "$rc" != 0 ]; then
    say "[fail] $b: copy exited $rc"
    FAILED="$FAILED $b"
    continue
  fi

  say "       $nf file(s) copied$( [ "$nskip" -gt 0 ] && printf ', %s unreadable skipped' "$nskip" )"
  verify_one "$b" "$s" "$d"
  COPIED=$((COPIED + 1))
done

say ""
say "[done] $COPIED of $NFOUND benchmark(s) copied into $DEST"
du -sh "$DEST" 2>/dev/null

# The executables must stay executable through git; git only records one
# bit, so set it explicitly rather than trusting the source permissions.
find "$DEST" -type f -name '*_base.spectre_safebet-m64' -exec chmod +x {} + 2>/dev/null

if [ -n "$FAILED" ]; then
  say ""
  say "FAILED:$FAILED"
  say "Re-run with BENCHES='"'"'<names>'"'"' to retry just those."
fi

# A benchmark that is missing one input file does not fail loudly later:
# gem5 runs the whole fast-forward and then spins on the error path, so
# say it here, name the files, and exit non-zero.
if [ -n "$PROBLEMS" ]; then
  say ""
  say "=============================================================="
  say "INCOMPLETE: $NBAD benchmark(s) are missing files or have the"
  say "wrong size. The benchmark will NOT fail cleanly when it runs:"
  say "gem5 completes the fast-forward and then spins, holding a core."
  say ""
  printf '%s' "$PROBLEMS" | sed 's/^/  /'
  say ""
  say "If a file is unreadable at the source, ask the course staff for"
  say "read access; nothing here can work around it."
  say "Re-check an existing tree any time with: ./bench_copy.sh verify"
  say "=============================================================="
  [ "$ALLOW_PARTIAL" = "1" ] || exit 2
else
  say ""
  say "[done] every file verified against the source"
fi

say ""
say "Next, to carry these over through git:"
say "  git add benches"
say "  git commit -m 'Add SPEC inputs for the WIB sweep'"
say "  git push"
say ""
say "and on the machine that runs the sweep, 'git pull'. The configs"
say "rewrite the eceprog paths to ./benches automatically, so no further"
say "change is needed."

[ -z "$FAILED" ] || exit 1
