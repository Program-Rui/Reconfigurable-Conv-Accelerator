#!/bin/bash

# ==============================================================================
# Script Name: run_syn.sh
# Usage: bash run_syn.sh [period_ns]
# Description: Design Compiler synthesis of the core (conv_acc_core, level 1 of
#              docs/chip_io_plan.md) with the ADFP N16 tt0p8v25c libraries.
#              Runs from any directory; results go to 02_syn/core/.
# ==============================================================================

# ================User Manual===============
# bash run_syn.sh            -> clock period 1.0 ns
# bash run_syn.sh 0.8        -> clock period 0.8 ns
# Library search root (default below) can be changed with ADFP_IP; a library
# that is found more than once (or not at all) can be given directly:
#   csh: setenv ADFP_IP <dir>   setenv STD_DB <file.db>   setenv SRAM_DB <file.db>
# Outputs in 02_syn/core/:
#   conv_acc_core_syn.{v,sdf,sdc,ddc}   netlist, delays, constraints, database
#   reports/*.rpt                      area, timing, qor, violators, references
#   syn.log                            full DC log
# The last lines print a short summary (area, slack, checks).

cd "$(dirname "$0")" || exit 1

PERIOD=${1:-1.0}
ADFP_IP=${ADFP_IP:-/usr/cad/ADFP/Executable_Package/Collaterals/IP}

# find_one <file name> : print the single match under ADFP_IP, or fail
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

OUT=core
rm -rf "$OUT"
mkdir -p "$OUT/reports" "$OUT/work"

export SYN_PERIOD="$PERIOD" STD_DB SRAM_DB
echo "Running dc_shell (period $PERIOD ns), log: 02_syn/$OUT/syn.log ..."
( cd "$OUT" && dc_shell -f ../scripts/syn_core.tcl > syn.log 2>&1 )

# ------------------------------------------------------------------ summary
LOG=$OUT/syn.log
RPT=$OUT/reports
if [ ! -f "$OUT/conv_acc_core_syn.v" ]; then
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
n_m512=$(grep -c "^ *TS1N16ADFPCLLLVTA512X45M4SWSHOD " "$OUT/conv_acc_core_syn.v")
n_m128=$(grep -c "^ *TS1N16ADFPCLLLVTA128X64M4SWSHOD " "$OUT/conv_acc_core_syn.v")
echo "SYN core : period $PERIOD ns"
echo "  area   : total $area_total, macros $area_macro (512x45 x$n_m512, 128x64 x$n_m128)"
echo "  timing : worst setup slack $slack, TNS $tns, worst hold slack $hold"
echo "  checks : errors $n_err, latches $n_latch, unresolved $n_unres, violations (without area/leakage goals) $n_viol"
echo "  groups : ${viol:-none}"
if [ "$n_err" -eq 0 ] && [ "$n_latch" -eq 0 ] && [ "$n_unres" -eq 0 ] && [ "$n_viol" -eq 0 ]; then
    echo "SYN CLEAN (period $PERIOD ns)"
else
    echo "SYN HAS ISSUES (period $PERIOD ns), see 02_syn/$OUT/reports and syn.log"
fi
