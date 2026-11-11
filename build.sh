#!/usr/bin/env bash

# Really just here for reference.
# Might want to update with arm

ADDED_FLAGS=(
    --install-hooks
    --linker=mold
)

scons USE_HDF5=0 "${ADDED_FLAGS[@]}" -j 5 build/ECE565-X86/gem5.debug

