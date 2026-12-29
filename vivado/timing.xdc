# 125 MHz, the PYNQ-Z2 board clock.
create_clock -name aclk -period 8.000 [get_ports aclk]
set_property HD.CLK_SRC BUFGCTRL_X0Y0 [get_ports aclk]

# The blocks on both sides share this clock tree. The virtual clock stands for their
# flops, with the slow-corner insertion delay that aclk gets inside this block.
create_clock -name neighbour -period 8.000
set_clock_latency 1.650 [get_clocks neighbour]

# Setup budget: each neighbour uses up to 2 ns of the cycle on its side.
set_input_delay  -clock neighbour -max 2.000 [get_ports -filter {DIRECTION == IN && NAME != "aclk"}]
set_output_delay -clock neighbour -max 2.000 [all_outputs]

# Hold at the ports depends on where the neighbours are placed, so it is checked in the
# full design. Hold between flops inside this block is checked here.
set_false_path -hold -from [get_ports -filter {DIRECTION == IN && NAME != "aclk"}]
set_false_path -hold -to   [all_outputs]
