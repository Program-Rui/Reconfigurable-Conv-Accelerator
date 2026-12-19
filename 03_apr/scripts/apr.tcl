# Innovus APR of chip_top (docs/apr_plan.md). Called by 03_apr/run_apr.sh
# from 03_apr/run/; inputs come from the environment: APR_STAGE, APR_PERIOD,
# NETLIST and the collateral paths (see run_apr.sh).
# Stage floorplan (P8a): read design, floorplan, pad ring, SRAM placement,
# power ring / stripes / rails, checks, summary.

set STAGE  $::env(APR_STAGE)
set PERIOD $::env(APR_PERIOD)
file mkdir reports

# summary file read by run_apr.sh: one "key value" per line
set SUM [open reports/summary.txt w]
proc sum {key value} {
    global SUM
    puts $SUM "$key $value"
    flush $SUM
}
# progress marker: apr.log and the summary show the last step reached, so a
# run that stops or is killed by the time limit says where it was
proc step {name} {
    puts "APR-STEP $name [clock format [clock seconds] -format %H:%M:%S]"
    sum step $name
}

# ------------------------------------------------------------------ constraints
# Same as 02_syn/scripts/chip.sdc without the DC-only commands. The clock is
# ideal until CTS and propagated afterwards.
set P $PERIOD
set fd [open chip_apr.sdc w]
puts $fd "create_clock -name clk -period $P \[get_ports clk\]"
puts $fd "set_clock_uncertainty -setup [expr {0.05 * $P}] \[get_clocks clk\]"
puts $fd "set_clock_uncertainty -hold 0.02 \[get_clocks clk\]"
puts $fd "set_clock_transition 0.03 \[get_clocks clk\]"
puts $fd "set_false_path -from \[get_ports rst_n\]"
puts $fd "set_input_delay [expr {0.5 * $P}] -clock clk \[get_ports {start in_valid in_cmd* in_data*}\]"
puts $fd "set_output_delay [expr {0.1 * $P}] -clock clk \[all_outputs\]"
puts $fd "set_input_transition 0.05 \[get_ports {start in_valid in_cmd* in_data*}\]"
puts $fd "set_load 0.005 \[all_outputs\]"
close $fd

# ------------------------------------------------------------------ read
set init_verilog   $::env(NETLIST)
set init_top_cell  chip_top
set init_lef_file  [list $::env(TECH_LEF) $::env(STD_LEF) $::env(SRAM_LEF) $::env(IO_LEF)]
set init_mmmc_file ../scripts/mmmc.tcl
set init_pwr_net   {VDD VDDPST}
set init_gnd_net   {VSS}
step init_design
init_design
setDesignMode -process 16

# ------------------------------------------------------------------ helpers
proc cell_w {name} { return [dbGet [dbGet -p head.libCells.name $name].size_x] }
proc cell_h {name} { return [dbGet [dbGet -p head.libCells.name $name].size_y] }
# instance pointers whose cell name matches a glob pattern
# dbGet -p returns the object owning the matched attribute (here the cell);
# -p2 goes one level further up, to the instance.
proc insts_of {pattern} { return [dbGet -e -p2 top.insts.cell.name $pattern] }

# ------------------------------------------------------------------ die size
# Pad-limited (docs/apr_plan.md 2.1): 16 pads per side between two corners,
# plus PAD_GAP of filler per side; the core keeps CORE_GAP inside the pads for
# the power ring.
set PADS_PER_SIDE 16
set PAD_GAP  20.0
set CORE_GAP 15.0
set pad_w [cell_w PDCDG_V]
set pad_d [cell_h PDCDG_V]
set cor_w [cell_w PCORNER]
set cor_h [cell_h PCORNER]
set cor   [expr {max($cor_w, $cor_h, $pad_d)}]
set die   [expr {ceil(2 * $cor + $PADS_PER_SIDE * $pad_w + $PAD_GAP)}]
set marg  [expr {$cor + $CORE_GAP}]
step floorplan
floorPlan -d $die $die $marg $marg $marg $marg

# ------------------------------------------------------------------ pad ring
# Map every signal pad to its top-level port (net on its PAD pin).
unset -nocomplain pad_of pad_side
array set pad_of {}
foreach i [insts_of PDCDG_*] {
    set t [dbGet -e -p2 $i.instTerms.cellTerm.name PAD]
    # dbGet returns Tcl lists: a bit-blasted name such as in_data[3] comes
    # back braced, so take the element, not the list
    if {$t ne ""} {
        set pad_of([lindex [dbGet [lindex $t 0].net.name] 0]) [lindex [dbGet $i.name] 0]
    }
}
proc bus {name lo hi} {
    set l {}
    for {set b $lo} {$b <= $hi} {incr b} { lappend l "${name}\[$b\]" }
    return $l
}
# Ports per side (docs/chip_io_plan.md 5.2); power pads go in the middle.
# Not named "side": Innovus already owns a global scalar of that name.
set pad_side(left)   [concat clk rst_n start in_valid [bus in_cmd 0 1] [bus in_data 0 7]]
set pad_side(bottom) [concat [bus in_data 8 15] busy out_valid [bus out_data 0 3]]
set pad_side(right)  [bus out_data 4 17]
set pad_side(top)    [bus out_data 18 31]

set n_pad_missing 0
set fd [open chip_top.io w]
puts $fd "(globals\n    version = 3\n    io_order = default\n)"
puts $fd "(iopad"
foreach {corner_side corner_inst} {bottomleft corner_ll bottomright corner_lr topright corner_ur topleft corner_ul} {
    addInst -cell PCORNER -inst $corner_inst -physical
    puts $fd "    ($corner_side\n        (inst name=\"$corner_inst\")\n    )"
}
foreach s {left bottom right top} {
    puts $fd "    ($s"
    set names {}
    foreach port $pad_side($s) {
        if {[info exists pad_of($port)]} {
            lappend names $pad_of($port)
        } else {
            puts "**ERROR: (APR-PAD) no pad found for port $port"
            incr n_pad_missing
        }
    }
    set mid [expr {[llength $names] / 2}]
    set names [linsert $names $mid u_pad_vdd_$s u_pad_vddpst_$s]
    foreach n $names { puts $fd "        (inst name=\"$n\")" }
    puts $fd "    )"
}
puts $fd ")"
close $fd
step pad_ring
loadIoFile chip_top.io

addIoFiller -cell {PFILLER10080 PFILLER01008 PFILLER00048 PFILLER00001} -prefix iofill

# ------------------------------------------------------------------ SRAM placement
# IFMAP macros in a row along the bottom of the core, WEIGHT macros along the
# top (mirrored), both centred; the PE array is placed between them.
set cbox [lindex [dbGet top.fPlan.coreBox] 0]
lassign $cbox cx0 cy0 cx1 cy1
set MACRO_GAP 10.0
proc place_row {insts y orient} {
    global cx0 cx1 MACRO_GAP
    set total [expr {-$MACRO_GAP}]
    foreach i $insts { set total [expr {$total + [dbGet $i.cell.size_x] + $MACRO_GAP}] }
    set x [expr {($cx0 + $cx1 - $total) / 2.0}]
    foreach i $insts {
        set w [dbGet $i.cell.size_x]
        set h [dbGet $i.cell.size_y]
        set yy [expr {$orient eq "R0" ? $y : $y - $h}]
        placeInstance [dbGet $i.name] $x $yy $orient -fixed
        set x [expr {$x + $w + $MACRO_GAP}]
    }
}
set ifmap_srams  {}
set weight_srams {}
foreach i [insts_of TS1N16*] {
    if {[string match *weight_sram* [dbGet $i.name]]} {
        lappend weight_srams $i
    } else {
        lappend ifmap_srams $i
    }
}
place_row [lsort -command {apply {{a b} {string compare [dbGet $a.name] [dbGet $b.name]}}} $ifmap_srams] \
    [expr {$cy0 + $MACRO_GAP}] R0
place_row [lsort -command {apply {{a b} {string compare [dbGet $a.name] [dbGet $b.name]}}} $weight_srams] \
    [expr {$cy1 - $MACRO_GAP}] MX
step srams
addHaloToBlock 2 2 2 2 -allBlock
saveDesign 01_floorplan.enc

# ------------------------------------------------------------------ power
clearGlobalNets
globalNetConnect VDD    -type pgpin -pin VDD    -all -override
globalNetConnect VDD    -type pgpin -pin VDDM   -all -override
globalNetConnect VSS    -type pgpin -pin VSS    -all -override
globalNetConnect VDDPST -type pgpin -pin VDDPST -all -override
globalNetConnect VDD    -type tiehi -all -override
globalNetConnect VSS    -type tielo -all -override

# ring and stripes on the highest horizontal / vertical routing layers
# (the aluminium pad / redistribution layer, if listed, is left out)
set rlayers {}
foreach l [dbGet -p head.layers.type routing] {
    if {![regexp -nocase {^(AP|RDL)} [dbGet $l.name]]} { lappend rlayers $l }
}
set BOT [dbGet [lindex $rlayers 0].name]
set TOP [dbGet [lindex $rlayers end].name]
set H ""
set V ""
foreach l $rlayers {
    if {[string match -nocase h* [dbGet $l.direction]]} { set H [dbGet $l.name] } else { set V [dbGet $l.name] }
}
# lower of the two power-grid layers (rlayers is ordered bottom to top)
set names {}
foreach l $rlayers { lappend names [dbGet $l.name] }
set PG_LO [expr {[lsearch $names $H] < [lsearch $names $V] ? $H : $V}]
sum power_layers "$H/$V (bottom $BOT, top $TOP)"
# one copy of a repeated power-planner warning is enough in the log
catch {setMessageLimit 20 IMPPP 570}

step ring
addRing -nets {VDD VSS} -type core_rings -follow core \
    -layer [list top $H bottom $H left $V right $V] \
    -width 3 -spacing 1.5 -offset 1.5

step stripes
# Stripes only via to each other and to the ring ($PG_LO..$TOP). With the via
# stack reaching down to $BOT, addStripe kept retrying blocked VIA7 cuts at
# the ring (IMPPP-570) and did not finish; the rails get their vias from
# editPowerVia after sroute instead.
setAddStripeMode -stacked_via_bottom_layer $PG_LO -stacked_via_top_layer $TOP
addStripe -nets {VDD VSS} -layer $V -direction vertical \
    -width 2 -spacing 1 -set_to_set_distance 50 -start_from left -start_offset 20
addStripe -nets {VDD VSS} -layer $H -direction horizontal \
    -width 2 -spacing 1 -set_to_set_distance 50 -start_from bottom -start_offset 20

# sroute in passes. Pad pins: only the core supply pads; the VDD / VSS pins
# of the signal pads are joined around the ring by pad and filler abutment.
set SR_OPT [list -nets {VDD VSS} -layerChangeRange [list $BOT $TOP] \
    -targetViaLayerRange [list $BOT $TOP] -allowJogging 1 -allowLayerChange 1]
step sroute_core
sroute -connect {corePin floatingStripe} {*}$SR_OPT
step rail_vias
# vias from the $BOT followpins up to the stripes that cross them
editPowerVia -add_vias 1 -orthogonal_only 1 -nets {VDD VSS} \
    -bottom_layer $BOT -top_layer $TOP
step sroute_block
sroute -connect {blockPin} {*}$SR_OPT
step sroute_pad
set vdd_pads {}
foreach i [insts_of PVDD1*] { lappend vdd_pads [lindex [dbGet $i.name] 0] }
sroute -connect {padPin} -inst $vdd_pads {*}$SR_OPT
saveDesign 02_power.enc

# ------------------------------------------------------------------ checks
# "type:count" of the current markers, most frequent first (at most 4)
proc marker_tally {} {
    if {[catch {dbGet -e top.markers.subType} types] || $types eq ""} {
        if {[catch {dbGet -e top.markers.type} types]} { return "n/a" }
    }
    set cnt [dict create]
    foreach t $types { dict incr cnt $t }
    set l {}
    foreach {t n} $cnt { lappend l [list $t $n] }
    set out {}
    foreach e [lrange [lsort -integer -decreasing -index 1 $l] 0 3] {
        lappend out "[lindex $e 0]:[lindex $e 1]"
    }
    return [join $out ", "]
}
clearDrc
step check_conn
verifyConnectivity -type special -noAntenna -error 100000 -report reports/conn_special.rpt
set n_conn [llength [dbGet -e top.markers]]
sum conn_types [marker_tally]
clearDrc
step check_drc
verify_drc -limit 100000 -report reports/drc.rpt
set n_drc [llength [dbGet -e top.markers]]
sum drc_types [marker_tally]

# ------------------------------------------------------------------ summary
proc n_placed {insts} {
    set n 0
    foreach i $insts { if {[dbGet $i.pStatus] ne "unplaced"} { incr n } }
    return $n
}
set pads [concat [insts_of PDCDG_*] [insts_of PVDD*] [insts_of PCORNER]]
set srams [insts_of TS1N16*]
sum die          "[format %.3f $die] x [format %.3f $die]"
sum core         "{$cbox}"
sum pads_total   [llength $pads]
sum pads_placed  [n_placed $pads]
sum pads_missing $n_pad_missing
sum io_fillers   [llength [insts_of PFILLER*]]
sum srams_total  [llength $srams]
sum srams_placed [n_placed $srams]
sum rings        [llength [dbGet -e top.nets.sWires.shape ring]]
sum stripes      [llength [dbGet -e top.nets.sWires.shape stripe]]
sum conn_special $n_conn
sum drc          $n_drc
sum done         1
close $SUM
exit
