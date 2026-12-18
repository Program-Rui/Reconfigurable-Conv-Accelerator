# Timing constraints of the chip (chip_top). Sourced by syn.tcl, which sets
# PERIOD (ns). Library units are assumed to be ns / pF.

create_clock -name clk -period $PERIOD [get_ports clk]
set_clock_uncertainty -setup [expr {0.05 * $PERIOD}] [get_clocks clk]
set_clock_uncertainty -hold  0.02                   [get_clocks clk]
set_clock_transition  0.03 [get_clocks clk]

# Clock and reset trees are built in APR (the ideal network also covers the
# pad between the clk port and the flops).
set_ideal_network [get_ports {clk rst_n}]
set_false_path -from [get_ports rst_n]

# Same hold fixing as the core (SRAM macro inputs, see core.sdc).
set_fix_hold [get_clocks clk]

# Pins. The testbench drives inputs and samples outputs at the falling edge,
# so both get half a period, pad delay included. Every input pad feeds a
# register of conv_acc_io and every output pad is driven by a core register.
set data_in [remove_from_collection [all_inputs] [get_ports {clk rst_n}]]
set_input_delay      [expr {0.5 * $PERIOD}] -clock clk $data_in
set_output_delay     [expr {0.5 * $PERIOD}] -clock clk [all_outputs]
set_input_transition 0.05  $data_in
set_load             0.005 [all_outputs]

# Pads are placed as they are; the power pads have no signal pins and would
# otherwise be removed as unused cells.
set_dont_touch [get_cells -hierarchical -filter "ref_name =~ PDCDG_* || ref_name =~ PVDD*"]
