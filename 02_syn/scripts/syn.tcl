# Design Compiler script (docs/chip_io_plan.md section 6).
# Called by 02_syn/run_syn.sh from 02_syn/<target>/; inputs come from the
# environment: SYN_TARGET (core / chip), SYN_TOP, SYN_PERIOD (ns), STD_DB,
# SRAM_DB, IO_DB (chip only).

set TARGET  $env(SYN_TARGET)
set TOP     $env(SYN_TOP)
set PERIOD  $env(SYN_PERIOD)
set STD_DB  $env(STD_DB)
set SRAM_DB $env(SRAM_DB)
set LIBS    [list $STD_DB $SRAM_DB]
if {$TARGET == "chip"} {
    lappend LIBS $env(IO_DB)
}
set RTL_DIR ../../01_rtl/rtl

# ------------------------------------------------------------------ libraries
set lib_dirs [list .]
foreach lib $LIBS { lappend lib_dirs [file dirname $lib] }
set_app_var search_path       [concat $lib_dirs $search_path]
set_app_var target_library    [list $STD_DB]
set_app_var synthetic_library [list dw_foundation.sldb]
set_app_var link_library      [concat [list *] $LIBS $synthetic_library]
set_app_var verilogout_no_tri true
define_design_lib WORK -path ./work

# ------------------------------------------------------------------ read
# ADFP_SRAM: sram_sp_macro instantiates the TS1N macros (resolved from SRAM_DB);
# chip_top instantiates the stdio pads (resolved from IO_DB)
set rtl_files [lsort [glob $RTL_DIR/*.v]]
analyze -format verilog -define {ADFP_SRAM} $rtl_files
elaborate $TOP
current_design $TOP
if {[link] == 0} {
    echo "Error: link failed"
    exit 1
}
check_design > reports/check_design.rpt

# ------------------------------------------------------------------ constraints
source ../scripts/${TARGET}.sdc
set_max_area 0

# ------------------------------------------------------------------ compile
compile_ultra
# Hold fixing (set_fix_hold in the SDC). compile_ultra alone left the SRAM
# macro inputs failing hold (first runs, 1.0 ns), so an incremental pass that
# only fixes hold runs afterwards.
compile -incremental_mapping -only_hold_time
change_names -rules verilog -hierarchy

# ------------------------------------------------------------------ reports
report_area                                  > reports/area.rpt
report_area -hierarchy                       > reports/area_hier.rpt
report_timing -delay_type max -max_paths 10  > reports/timing_max.rpt
report_timing -delay_type min -max_paths 5   > reports/timing_min.rpt
report_qor                                   > reports/qor.rpt
report_constraint -all_violators             > reports/violators.rpt
report_reference                             > reports/reference.rpt

# ------------------------------------------------------------------ outputs
# Chip: before CTS (APR) the clock pad output drives every register clock pin,
# so its computed delay is hundreds of ns and would swallow the clock in GLS.
# Timing above uses an ideal clock (zero latency, chip.sdc), so the SDF gets
# the same ideal clock: the clock pad arcs are annotated to 0.
if {$TARGET == "chip"} {
    set_annotated_delay -cell 0 -from [get_pins u_pad_clk/PAD] -to [get_pins u_pad_clk/C]
    set_annotated_delay -cell 0 -from [get_pins u_pad_clk/IE]  -to [get_pins u_pad_clk/C]
}
write -format ddc     -hierarchy -output ${TOP}_syn.ddc
write -format verilog -hierarchy -output ${TOP}_syn.v
write_sdf -version 2.1 ${TOP}_syn.sdf
write_sdc ${TOP}_syn.sdc
exit
