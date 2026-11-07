#!/usr/bin/env bash
# Usage: ./run_sweep.sh <label> [extra config args...]
# Runs all five benchmarks in parallel. Results go to results/<label>/<bench>/
GEM5=${GEM5:-./build/ECE565-X86/gem5.opt}
label=$1; shift

for b in lbm_s mcf_s bwaves_s exchange2_s nab_s; do
  $GEM5 -re --outdir=results/$label/$b configs/spec/spec_se_project_config.py \
    --cpu-type=O3CPU -b $b --caches --l2cache --enable-fast-forward "$@" &
done
wait