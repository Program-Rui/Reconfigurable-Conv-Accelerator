# MMMC setup for Innovus (docs/apr_plan.md section 4): one tt library corner,
# setup analysed with the worst RC, hold with the best RC.
# Files come from the environment set by 03_apr/run_apr.sh; the SDC is
# written by apr.tcl into the run directory.

create_library_set -name lib_tt \
    -timing [list $::env(STD_LIB) $::env(SRAM_LIB) $::env(IO_LIB)]

create_rc_corner -name rc_worst -qx_tech_file $::env(QRC_WORST)
create_rc_corner -name rc_best  -qx_tech_file $::env(QRC_BEST)

create_delay_corner -name dc_setup -library_set lib_tt -rc_corner rc_worst
create_delay_corner -name dc_hold  -library_set lib_tt -rc_corner rc_best

create_constraint_mode -name func -sdc_files [list chip_apr.sdc]

create_analysis_view -name view_setup -constraint_mode func -delay_corner dc_setup
create_analysis_view -name view_hold  -constraint_mode func -delay_corner dc_hold

set_analysis_view -setup [list view_setup] -hold [list view_hold]
