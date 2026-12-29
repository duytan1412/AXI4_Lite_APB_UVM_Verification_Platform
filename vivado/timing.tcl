# Out-of-context synthesis, place and route of the bridge with its GPIO.
#   vivado -mode batch -source vivado/timing.tcl -tclargs <output directory>

set root [file normalize [file join [file dirname [info script]] ..]]
set out  [file normalize [lindex $argv 0]]
file mkdir $out

read_verilog -sv [list $root/rtl/axi_lite_to_apb_bridge.sv $root/rtl/apb_gpio.sv $root/rtl/axi_gpio_control.sv]
read_xdc $root/vivado/timing.xdc
synth_design -top axi_gpio_control -part xc7z020clg400-1 -mode out_of_context
opt_design
place_design
route_design

report_timing_summary -file $out/timing_summary.rpt
report_utilization -hierarchical -file $out/utilization.rpt
report_methodology -file $out/methodology.rpt

# AXI allows no combinational path from an input to an output.
set paths [get_timing_paths -from [all_inputs] -to [all_outputs] -max_paths 100]
puts "INPUT_TO_OUTPUT_PATHS [llength $paths]"
report_timing -from [all_inputs] -to [all_outputs] -max_paths 10 -file $out/input_to_output.rpt
