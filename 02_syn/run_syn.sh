#!/bin/bash

# ==============================================================================
# Script Name: run_syn.sh
# Usage: bash run_syn.sh [core|chip] [period_ns]
# Description: Design Compiler synthesis with the ADFP N16 tt libraries
#              (docs/chip_io_plan.md section 6):
#                core : conv_acc_core (synthesis 1)
#                chip : chip_top = pads + conv_acc_io + core (synthesis 2)
#              Runs from any directory; results go to 02_syn/<target>/.
# ==============================================================================

# ================User Manual===============
# bash run_syn.sh            -> core, clock period 1.0 ns
# bash run_syn.sh 0.8        -> core, clock period 0.8 ns
# bash run_syn.sh chip 1.0   -> chip, clock period 1.0 ns
# Library search root (default below) can be changed with ADFP_IP; a library
# that is found more than once (or not at all) can be given directly:
#   csh: setenv ADFP_IP <dir>   setenv STD_DB <file.db>   setenv SRAM_DB <file.db>
#        setenv IO_DB <file.db>  (stdio, chip only)
# Outputs in 02_syn/<target>/:
#   <top>_syn.{v,sdf,sdc,ddc}   netlist, delays, constraints, database
#   reports/*.rpt               area, timing, qor, violators, references
#   syn.log                     full DC log
# The last lines print a short summary (area, slack, checks).

cd "$(dirname "$0")" || exit 1

TARGET=core
case "$1" in
    core|chip) TARGET=$1; shift ;;
esac
PERIOD=${1:-1.0}
ADFP_IP=${ADFP_IP:-/usr/cad/ADFP/Executable_Package/Collaterals/IP}
case "$TARGET" in
    core) TOP=conv_acc_core ;;
    chip) TOP=chip_top ;;
esac

# find_one <file name pattern> : print the single match under ADFP_IP, or fail
find_one() {
    local hits n
    hits=$(find "$ADFP_IP" -name "$1" 2>/dev/null)
    n=$(printf '%s\n' "$hits" | grep -c .)
    if [ "$n" -ne 1 ]; then
        echo "Error: $n files named $1 under $ADFP_IP" >&2
        [ -n "$hits" ] && printf '  %s\n' $hits >&2
        return 1
    fi
    echo "$hits"
}

if [ -z "$STD_DB" ];  then STD_DB=$(find_one N16ADFP_StdCelltt0p8v25c.db)        || exit 1; fi
if [ -z "$SRAM_DB" ]; then SRAM_DB=$(find_one N16ADFP_SRAM_tt0p8v0p8v25c_100a.db) || exit 1; fi
echo "STD_DB  : $STD_DB"
echo "SRAM_DB : $SRAM_DB"
IO_DB=${IO_DB:-}
if [ "$TARGET" = chip ]; then
    if [ -z "$IO_DB" ]; then IO_DB=$(find_one N16ADFP_StdIOtt0p8v1p8v25c.db) || exit 1; fi
    echo "IO_DB   : $IO_DB"
fi

OUT=$TARGET
rm -rf "$OUT"
mkdir -p "$OUT/reports" "$OUT/work"

export SYN_TARGET="$TARGET" SYN_TOP="$TOP" SYN_PERIOD="$PERIOD" STD_DB SRAM_DB IO_DB
echo "Running dc_shell ($TARGET, period $PERIOD ns), log: 02_syn/$OUT/syn.log ..."
( cd "$OUT" && dc_shell -f ../scripts/syn.tcl > syn.log 2>&1 )

# ------------------------------------------------------------------ summary
LOG=$OUT/syn.log
RPT=$OUT/reports
NET=$OUT/${TOP}_syn.v
if [ ! -f "$NET" ]; then
    echo "SYN FAILED : no netlist written, see 02_syn/$LOG"
    grep -m 3 "^Error" "$LOG"
    exit 1
fi
area_total=$(awk '/Total cell area/ {print $4}' "$RPT/area.rpt")
area_macro=$(awk '/Macro\/Black Box area/ {print $4}' "$RPT/area.rpt")
slack=$(awk '/slack \(/ {print $NF, $2; exit}' "$RPT/timing_max.rpt")
hold=$(awk '/slack \(/ {print $NF, $2; exit}' "$RPT/timing_min.rpt")
tns=$(awk '/Total Negative Slack/ {print $NF; exit}' "$RPT/qor.rpt")
n_err=$(grep -c "^Error" "$LOG")
n_latch=$(grep -c "| *Latch *|" "$LOG")
n_unres=$(grep -c "Unable to resolve reference" "$LOG")
# Violations per constraint group of report_constraint -all_violators.
# max_area (set_max_area 0 asks for the smallest area) and max_leakage_power
# (leakage optimization target of compile_ultra) are optimization goals that
# are always "violated", so they are listed but not counted as issues.
viol=$(awk '/VIOLATED/ {n[s]++; next}
            /^ +(max|min)_/ {s=$1}
            END {for (k in n) printf "%s %d, ", k, n[k]}' "$RPT/violators.rpt")
n_viol=$(awk '/VIOLATED/ && s != "max_area" && s != "max_leakage_power" {n++; next}
              /^ +(max|min)_/ {s=$1}
              END {print n + 0}' "$RPT/violators.rpt")
n_m512=$(grep -c "^ *TS1N16ADFPCLLLVTA512X45M4SWSHOD " "$NET")
n_m128=$(grep -c "^ *TS1N16ADFPCLLLVTA128X64M4SWSHOD " "$NET")
n_pad=$(grep -c "^ *PDCDG_[HV] " "$NET")
n_pwr=$(grep -c "^ *PVDD[12]CDGM_[HV] " "$NET")
echo "SYN $TARGET : period $PERIOD ns"
echo "  area   : total $area_total, macros $area_macro (512x45 x$n_m512, 128x64 x$n_m128)"
clk_ok=1
if [ "$TARGET" = chip ]; then
    # clock pad PAD->C delay written to the SDF (must be ideal, see syn.tcl)
    clk_pad=$(grep -A 8 "(INSTANCE u_pad_clk)" "$OUT/${TOP}_syn.sdf" | awk '/IOPATH PAD C/ {print $4; exit}')
    clk_ok=$(echo "$clk_pad" | awk -F'[(:]' '{print ($2 != "" && $2 + 0 < 0.001) ? 1 : 0}')
    echo "  pads   : signal $n_pad, power $n_pwr, clock pad PAD->C in SDF ${clk_pad:-missing}"
fi
echo "  timing : worst setup slack $slack, TNS $tns, worst hold slack $hold"
echo "  checks : errors $n_err, latches $n_latch, unresolved $n_unres, violations (without area/leakage goals) $n_viol"
echo "  groups : ${viol:-none}"
if [ "$n_err" -eq 0 ] && [ "$n_latch" -eq 0 ] && [ "$n_unres" -eq 0 ] && [ "$n_viol" -eq 0 ] && [ "$clk_ok" -eq 1 ]; then
    echo "SYN CLEAN ($TARGET, period $PERIOD ns)"
else
    echo "SYN HAS ISSUES ($TARGET, period $PERIOD ns), see 02_syn/$OUT/reports and syn.log"
fi
