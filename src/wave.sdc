//Copyright (C)2014-2026 GOWIN Semiconductor Corporation.
//All rights reserved.
//File Title: Timing Constraints file
//Tool Version: V1.9.12 (64-bit) 
//Created Time: 2026-06-08 09:27:19
create_clock -name sys_ck -period 40 -waveform {0 20} [get_ports {sys_clk}]
create_clock -name dac_clk_out -period 16.667 -waveform {0 8.333} [get_ports {dac_clk}]
set_output_delay -clock dac_clk_out 2 -max [get_ports {dac_data*}]
set_output_delay -clock dac_clk_out -1.5 -min [get_ports {dac_data*}]
