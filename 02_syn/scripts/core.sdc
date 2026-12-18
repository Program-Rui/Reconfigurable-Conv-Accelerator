# Timing constraints of the core (conv_acc_core). Sourced by syn_core.tcl,
# which sets PERIOD (ns). Library units are assumed to be ns / pF.

create_clock -name clk -period $PERIOD [get_ports clk]
set_clock_uncertainty -setup [expr {0.05 * $PERIOD}] [get_clocks clk]
set_clock_uncertainty -hold  0.02                   [get_clocks clk]
set_clock_transition  0.03 [get_clocks clk]

# Clock and reset trees are built in APR.
set_ideal_network [get_ports {clk rst_n}]
set_false_path -from [get_ports rst_n]

# The SRAM macros need about 0.09 ns of hold on A / D / CEB / WEB, longer
# than a register clock-to-Q, so short register -> macro paths fail hold even
# with an ideal clock (first run: 88 endpoints, -0.05 ns). DC adds delay cells
# on those paths so the gate-level simulation with the DC SDF is clean; APR
# fixes hold again after clock tree synthesis.
set_fix_hold [get_clocks clk]

# Data ports. The testbench drives inputs and samples outputs at the falling
# edge, so both get half a period. In the chip, every core port connects to
# a register of conv_acc_io (docs/chip_io_plan.md section 1).
set data_in [remove_from_collection [all_inputs] [get_ports {clk rst_n}]]
set_input_delay      [expr {0.5 * $PERIOD}] -clock clk $data_in
set_output_delay     [expr {0.5 * $PERIOD}] -clock clk [all_outputs]
set_input_transition 0.05  $data_in
set_load             0.005 [all_outputs]
