#!/bin/bash

# ==============================================================================
# Script Name: run_rtl.sh
# Usage: ./run_rtl.sh <module_name> [clear] [nWave]
# Description: Automated script for VCS compilation and Verdi waveform viewing.
# ==============================================================================

# ================User Manual===============
# $1 = top module name
# $2 = optional: "nWave" to open waveform
# $3 = optional: "clear" to delete old files
# any of $2..$4 = optional: "golden" to regenerate ../00_sim/golden_data
#                 (it is also generated automatically when missing)

# 1. Clean up temporary simulation files if "clear" argument is provided
if [[ "$1" == "clear" || "$2" == "clear" || "$3" == "clear" ]]; then
    echo "Cleaning up old simulation files..."
    rm -rf unrSimv* simv* csrc* *.log *key *fsdb *Log *bak *el *report no_trace* vhdl* partition* dprof* clk* *DB *dir work *lib novas* vcdplus* *.dump sdfAnnotateInfo *.vcd *.ddc alib-52 *.svf model_autoread *.f
    if [[ "$1" == "clear" ]]; then
        echo "Clean completed. Exiting..."
        exit 0
    fi
    
fi

# 1b. Generate golden test vectors on this machine if they are missing,
#     or always when the "golden" argument is given.
GOLDEN_DIR=../00_sim/golden_data
if [[ "$2" == "golden" || "$3" == "golden" || "$4" == "golden" || ! -f "$GOLDEN_DIR/case_list.txt" ]]; then
    echo "Generating golden test vectors in $GOLDEN_DIR ..."
    if ! (cd ../00_sim && set -o pipefail && python3 generate_golden.py | tail -n 1); then
        echo "WARNING: golden generation failed (needs python3 + numpy); testbenches that read golden data will fail."
    fi
fi

# 2. Prepare environment and file list
rm -f run_rtl.f          # Remove old file list
mkdir -p fsdb           # Create directory for waveform files (FSDB)

# Search for all Verilog (.v) and SystemVerilog (.sv) files in specified directories
# and save their paths into run_rtl.f for VCS compilation.
echo "Generating file list: run_rtl.f"
find rtl tb -type f \( -name "*.v" -o -name "*.sv" \) | sort > run_rtl.f

# 3. Execute VCS Compilation and Simulation
# -R: Run simulation executable immediately after compilation
# -sverilog: Enable SystemVerilog support
# -f: Read source files from the specified list
# -top: Define the top-level module (Assumes naming convention: tb_<module_name>)
# +access+r: Enable read access for waveform dumping
# +fsdb+mda: Enable dumping of Multi-Dimensional Arrays (Memory/Arrays)
vcs -R -sverilog +v2k \
    -timescale=1ns/10ps \
    -f run_rtl.f \
    -top tb_$1 \
    +access+r +vcs+fsdbon +fsdb+mda \
    +fsdbfile+./fsdb/${1}_rtl.fsdb \
    -debug_access+all \
    -full64 -j2 -l run_rtl.log

# 4. Invoke Verdi for Waveform Analysis
# If "nWave" argument is detected, open Verdi and load the design and waveform.
if [[ "$2" == "nWave" || "$3" == "nWave" ]]; then
    echo "Launching Verdi..."
    verdi -f run_rtl.f -ssf ./fsdb/${1}_rtl.fsdb
fi