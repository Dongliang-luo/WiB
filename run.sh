#!/usr/bin/env bash

if [ -z "$1" ]; then
    echo "Usage: ./run.sh [BENCHMARK] [MEM_LIMIT=4GB]"
    echo "MEM_LIMIT is because docker might not have enough memory for the whole 8GB gem5 tries to get at the start"
    echo Valid benchmarks are: perlbench_s gcc_s bwaves_s mcf_s cactuBSSN_s deepsjeng_s \
        lbm_s omnetpp_s wrf_s xalancbmk_s specrand_is specrand_fs cam4_s pop2_s imagick_s nab_s \
        fotonik3d_s roms_s x264_s leela_s exchange2_s xz_s perlbench bzip2 gcc bwaves gamess mcf \
        milc zeusmp gromacs cactusADM leslie3d namd gobmk dealII soplex povray calculix hmmer \
        sjeng GemsFDTD libquantum h264ref tonto lbm omnetpp astar wrf sphinx3 xalancbmk specrand_i \
        specrand_f
else
    # in my docker I only have 8 GB so I need to limit the mem. U can change
    MEM_LIMIT="4GB"
    if [ -n "$2" ]; then
        MEM_LIMIT="$2"
    fi

    ./build/ECE565-X86/gem5.opt configs/spec/spec_se_project_config.py \
        --cpu-type=O3CPU -b "$1" --caches --l2cache \
        --enable-fast-forward --mem-size "$MEM_LIMIT"
fi
