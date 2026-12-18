#!/bin/bash

# ==============================================================================
# Script Name: run_gls.sh
# Usage: bash run_gls.sh [core|chip] [period_ns] [simv plusargs...]
# Description: Gate-level simulation of a netlist written by run_syn.sh, with
#              its SDF and the golden data of 00_sim:
#                core : conv_acc_core with tb_conv_acc_core (GLS 1)
#                chip : chip_top with tb_chip_top (GLS 2)
#              Runs from any directory; the simulation directory is
#              02_syn/gls_<target>/.
# ==============================================================================

# ================User Manual===============
# bash run_gls.sh 1.0                     -> core, all golden cases, period 1.0 ns
# bash run_gls.sh chip 1.0                -> chip, all golden cases
# bash run_gls.sh chip 1.0 +CASE=pdf_std  -> one case
# Use the period of the synthesis run (or a longer one).
# Library models are searched under ADFP_IP; a model found more than once (or
# not at all) can be given directly:
#   csh: setenv STD_V <stdcell.v>   setenv SRAM_V <sram.v>   setenv IO_V <stdio.v>
# Prints the testbench summary (one line per case and a final banner).

cd "$(dirname "$0")" || exit 1

TARGET=core
case "$1" in
    core|chip) TARGET=$1; shift ;;
esac
PERIOD=${1:-1.0}
[ $# -gt 0 ] && shift
ADFP_IP=${ADFP_IP:-/usr/cad/ADFP/Executable_Package/Collaterals/IP}
case "$TARGET" in
    core) TOP=conv_acc_core ;;
    chip) TOP=chip_top ;;
esac
NET=$TARGET/${TOP}_syn.v
SDF=$TARGET/${TOP}_syn.sdf

# find_one <file name> : print the single match under ADFP_IP, or fail
find_one() {
    local hits n
    hits=$(find "$ADFP_IP" -name "$1" 2>/dev/null)
    n=$(printf '%s\n' "$hits" | grep -c .)
    if [ "$n" -ne 1 ]; then
        echo "Error: $n files matching $1 under $ADFP_IP" >&2
        [ -n "$hits" ] && printf '  %s\n' $hits >&2
        return 1
    fi
    echo "$hits"
}

if [ ! -f "$NET" ] || [ ! -f "$SDF" ]; then
    echo "Error: $NET / $SDF not found, run bash run_syn.sh $TARGET first"
    exit 1
fi
if [ -z "$STD_V" ]; then STD_V=$(find_one N16ADFP_StdCell.v) || exit 1; fi
# All ADFP SRAM macros are in one model file (used as a -v library).
if [ -z "$SRAM_V" ]; then SRAM_V=$(find_one N16ADFP_SRAM_100a.v) || exit 1; fi
echo "STD_V  : $STD_V"
echo "SRAM_V : $SRAM_V"
LIBS=""
for f in $STD_V $SRAM_V; do LIBS="$LIBS -v $f"; done
if [ "$TARGET" = chip ]; then
    if [ -z "$IO_V" ]; then
        IO_V=$(find_one N16ADFP_StdIO.v) || {
            echo "Verilog files under the stdio directory (pick one with setenv IO_V):" >&2
            find "$ADFP_IP" -path "*StdIO*" -name "*.v" 2>/dev/null | sed 's/^/  /' >&2
            exit 1
        }
    fi
    echo "IO_V   : $IO_V"
    LIBS="$LIBS -v $IO_V"
fi

SIM=gls_$TARGET
rm -rf "$SIM"
mkdir -p "$SIM"
cd "$SIM" || exit 1

# -v       : library files, only the referenced cells are compiled
# -sdf     : annotate the DC delays onto the dut instance
# +neg_tchk: keep negative timing-check limits of the cell models
vcs -full64 -sverilog +v2k \
    -timescale=1ns/1ps \
    +define+TB_CLK_PERIOD=$PERIOD \
    ../$NET $LIBS ../../01_rtl/tb/tb_${TOP}.sv \
    -top tb_${TOP} \
    -sdf max:tb_${TOP}.dut:../$SDF \
    +neg_tchk \
    -o simv -l gls_compile.log > /dev/null
if [ ! -x simv ]; then
    echo "GLS FAILED : compile error, see 02_syn/$SIM/gls_compile.log"
    grep -m 3 "^Error" gls_compile.log
    exit 1
fi

./simv +GOLDEN_DIR=../../00_sim/golden_data "$@" -l gls.log
