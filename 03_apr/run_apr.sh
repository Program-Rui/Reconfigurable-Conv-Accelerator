#!/bin/bash

# ==============================================================================
# Script Name: run_apr.sh
# Usage: bash run_apr.sh [floorplan] [period_ns]
# Description: Innovus APR of the chip netlist from synthesis 2
#              (02_syn/chip/chip_top_syn.v), docs/apr_plan.md:
#                floorplan : read design, die / pad ring / SRAM placement,
#                            power ring, stripes and rails (P8a)
#              Runs from any directory; the run directory is 03_apr/run/.
# ==============================================================================

# ================User Manual===============
# bash run_apr.sh                  -> floorplan stage, clock period 1.0 ns
# bash run_apr.sh floorplan 1.1    -> floorplan stage, clock period 1.1 ns
# Run bash 02_syn/run_syn.sh chip <period> first (same period).
# Collateral is searched under ADFP_COLLAT (default below); a file found more
# than once (or not at all) can be given directly, csh:
#   setenv TECH_LEF <f>  setenv STD_LEF <f>  setenv SRAM_LEF <f>  setenv IO_LEF <f>
#   setenv STD_LIB <f>   setenv SRAM_LIB <f> setenv IO_LIB <f>
#   setenv QRC_WORST <f> setenv QRC_BEST <f>
# Outputs in 03_apr/run/: apr.log (Innovus log), innovus.out (console),
#   reports/, saved designs (*.enc). The last lines print a short summary.
# Look at the result in the GUI:
#   cd 03_apr/run ; innovus      then in Innovus: source 02_power.enc

cd "$(dirname "$0")" || exit 1

STAGE=floorplan
case "$1" in
    floorplan) STAGE=$1; shift ;;
esac
PERIOD=${1:-1.0}
ADFP_COLLAT=${ADFP_COLLAT:-/usr/cad/ADFP/Executable_Package/Collaterals}
NETLIST=../02_syn/chip/chip_top_syn.v

# find_one <find arguments...> : print the single match under ADFP_COLLAT, or fail
find_one() {
    local hits n
    hits=$(find "$ADFP_COLLAT" "$@" 2>/dev/null)
    n=$(printf '%s\n' "$hits" | grep -c .)
    if [ "$n" -ne 1 ]; then
        echo "Error: $n files match ($*) under $ADFP_COLLAT" >&2
        [ -n "$hits" ] && printf '  %s\n' $hits >&2
        return 1
    fi
    echo "$hits"
}

if [ ! -f "$NETLIST" ]; then
    echo "Error: $NETLIST not found, run bash 02_syn/run_syn.sh chip $PERIOD first"
    exit 1
fi
[ -z "$TECH_LEF" ]  && { TECH_LEF=$(find_one -name "N16ADFP_APR_Innovus_11M*.tlef")        || exit 1; }
[ -z "$STD_LEF" ]   && { STD_LEF=$(find_one -name N16ADFP_StdCell.lef)                     || exit 1; }
[ -z "$SRAM_LEF" ]  && { SRAM_LEF=$(find_one -name N16ADFP_SRAM_100a.lef)                  || exit 1; }
[ -z "$IO_LEF" ]    && { IO_LEF=$(find_one -name N16ADFP_StdIO.lef)                        || exit 1; }
[ -z "$STD_LIB" ]   && { STD_LIB=$(find_one -name N16ADFP_StdCelltt0p8v25c.lib)            || exit 1; }
[ -z "$SRAM_LIB" ]  && { SRAM_LIB=$(find_one -name N16ADFP_SRAM_tt0p8v0p8v25c_100a.lib)    || exit 1; }
[ -z "$IO_LIB" ]    && { IO_LIB=$(find_one -name N16ADFP_StdIOtt0p8v1p8v25c.lib)           || exit 1; }
[ -z "$QRC_WORST" ] && { QRC_WORST=$(find_one -path "*QRC*/worst/qrcTechFile")             || exit 1; }
[ -z "$QRC_BEST" ]  && { QRC_BEST=$(find_one -path "*QRC*/best/qrcTechFile")               || exit 1; }
for v in TECH_LEF STD_LEF SRAM_LEF IO_LEF STD_LIB SRAM_LIB IO_LIB QRC_WORST QRC_BEST; do
    printf '%-9s : %s\n' "$v" "${!v}"
done

RUN=run
rm -rf "$RUN"
mkdir -p "$RUN/reports"
NETLIST=$(cd "$(dirname "$NETLIST")" && pwd)/$(basename "$NETLIST")

export APR_STAGE="$STAGE" APR_PERIOD="$PERIOD" NETLIST \
       TECH_LEF STD_LEF SRAM_LEF IO_LEF STD_LIB SRAM_LIB IO_LIB QRC_WORST QRC_BEST
# Time limit (seconds) for the whole Innovus run; override with APR_TIMEOUT.
APR_TIMEOUT=${APR_TIMEOUT:-3600}
TLIM=""
command -v timeout > /dev/null && TLIM="timeout $APR_TIMEOUT"
echo "Running innovus ($STAGE, period $PERIOD ns, limit ${APR_TIMEOUT} s), log: 03_apr/$RUN/apr.log ..."
echo "  progress: grep APR-STEP 03_apr/$RUN/apr.log"
# stdin from /dev/null: if the script stops on a Tcl error, Innovus exits
# instead of waiting at its prompt.
( cd "$RUN" && $TLIM innovus -no_gui -overwrite -log apr -files ../scripts/apr.tcl \
      < /dev/null > innovus.out 2>&1 )
rc=$?

# ------------------------------------------------------------------ summary
LOG=$RUN/apr.log
SUM=$RUN/reports/summary.txt
n_err=$(grep -c "^\*\*ERROR" "$LOG" 2>/dev/null)
n_err=${n_err:-0}
# apr.tcl writes "done 1" as its last summary line; without it the script
# stopped on an error part way through.
if ! grep -q "^done 1" "$SUM" 2>/dev/null; then
    last=$(awk '$1 == "step" {s = $2} END {print s}' "$SUM" 2>/dev/null)
    if [ "$rc" -eq 124 ]; then
        echo "APR $STAGE FAILED (time limit ${APR_TIMEOUT} s hit in step ${last:-?}), see 03_apr/$LOG"
    else
        echo "APR $STAGE FAILED (script stopped in step ${last:-?}), see 03_apr/$LOG"
    fi
    grep -m 3 "^\*\*ERROR\|^Error\|invalid command" "$LOG" "$RUN/innovus.out" 2>/dev/null
    exit 1
fi
get() { awk -v k="$1" '$1 == k {$1 = ""; sub(/^ /, ""); print; exit}' "$SUM"; }
echo "APR $STAGE : period $PERIOD ns"
echo "  die    : $(get die) um, core box $(get core)"
echo "  pads   : placed $(get pads_placed) of $(get pads_total) (signal + power + corner), io fillers $(get io_fillers), ports without pad $(get pads_missing)"
echo "  srams  : placed $(get srams_placed) of $(get srams_total)"
echo "  power  : layers $(get power_layers), rings $(get rings), stripes $(get stripes)"
echo "  checks : innovus errors $n_err, power connectivity $(get conn_special), drc $(get drc)"
[ "$(get conn_special)" = "0" ] || echo "           connectivity by type: $(get conn_types)"
[ "$(get drc)" = "0" ]          || echo "           drc by type         : $(get drc_types)"
ok=1
[ "$n_err" -eq 0 ] || ok=0
[ "$(get pads_placed)" = "$(get pads_total)" ] || ok=0
[ "$(get srams_placed)" = "$(get srams_total)" ] || ok=0
[ "$(get conn_special)" = "0" ] || ok=0
[ "$(get drc)" = "0" ] || ok=0
if [ "$ok" -eq 1 ]; then
    echo "APR $STAGE CLEAN (period $PERIOD ns)"
else
    echo "APR $STAGE HAS ISSUES (period $PERIOD ns), see 03_apr/$RUN/reports and apr.log"
    grep -m 3 "^\*\*ERROR" "$LOG"
fi
