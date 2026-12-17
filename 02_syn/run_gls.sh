#!/bin/bash

# ==============================================================================
# Script Name: run_gls.sh
# Usage: bash run_gls.sh [period_ns] [simv plusargs...]
# Description: Gate-level simulation (GLS 1) of the core netlist written by
#              run_syn.sh, with its SDF, using 01_rtl/tb/tb_conv_acc_top.sv
#              and the golden data of 00_sim. Runs from any directory; the
#              simulation directory is 02_syn/gls/.
# ==============================================================================

# ================User Manual===============
# bash run_gls.sh 1.0                -> all golden cases, clock period 1.0 ns
# bash run_gls.sh 1.0 +CASE=pdf_std  -> one case
# Use the period of the synthesis run (or a longer one).
# Library models are searched under ADFP_IP; a model found more than once (or
# not at all) can be given directly:
#   csh: setenv STD_V <stdcell.v>   setenv SRAM_V "<512x45.v> <128x64.v>"
# Prints the testbench summary (one line per case and a final banner).

cd "$(dirname "$0")" || exit 1

PERIOD=${1:-1.0}
[ $# -gt 0 ] && shift
ADFP_IP=${ADFP_IP:-/usr/cad/ADFP/Executable_Package/Collaterals/IP}
NET=core/conv_acc_top_syn.v
SDF=core/conv_acc_top_syn.sdf

# find_one <name pattern> : print the single match under ADFP_IP, or fail
find_one() {
    local hits n
    hits=$(find "$ADFP_IP" -iname "$1" 2>/dev/null)
    n=$(printf '%s\n' "$hits" | grep -c .)
    if [ "$n" -ne 1 ]; then
        echo "ERROR: $n files matching $1 under $ADFP_IP" >&2
        [ -n "$hits" ] && printf '  %s\n' $hits >&2
        return 1
    fi
    echo "$hits"
}

if [ ! -f "$NET" ] || [ ! -f "$SDF" ]; then
    echo "ERROR: $NET / $SDF not found, run bash run_syn.sh first"
    exit 1
fi
if [ -z "$STD_V" ]; then STD_V=$(find_one "N16ADFP_StdCell*.v") || exit 1; fi
if [ -z "$SRAM_V" ]; then
    M1=$(find_one TS1N16ADFPCLLLVTA512X45M4SWSHOD.v) || exit 1
    M2=$(find_one TS1N16ADFPCLLLVTA128X64M4SWSHOD.v) || exit 1
    SRAM_V="$M1 $M2"
fi
echo "STD_V  : $STD_V"
echo "SRAM_V : $SRAM_V"

LIBS=""
for f in $STD_V $SRAM_V; do LIBS="$LIBS -v $f"; done

rm -rf gls
mkdir -p gls
cd gls || exit 1

# -v       : library files, only the referenced cells are compiled
# -sdf     : annotate the DC delays onto the dut instance
# +neg_tchk: keep negative timing-check limits of the cell models
vcs -full64 -sverilog +v2k \
    -timescale=1ns/1ps \
    +define+TB_CLK_PERIOD=$PERIOD \
    ../$NET $LIBS ../../01_rtl/tb/tb_conv_acc_top.sv \
    -top tb_conv_acc_top \
    -sdf max:tb_conv_acc_top.dut:../$SDF \
    +neg_tchk \
    -o simv -l gls_compile.log > /dev/null
if [ ! -x simv ]; then
    echo "GLS FAILED : compile error, see 02_syn/gls/gls_compile.log"
    grep -m 3 "^Error" gls_compile.log
    exit 1
fi

./simv +GOLDEN_DIR=../../00_sim/golden_data "$@" -l gls.log
