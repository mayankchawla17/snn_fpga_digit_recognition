# Creates the Vivado project for the camera + SNN design from the files in this repository.
# Usage (Vivado 2020.2 Tcl console):   cd <path to repo>/integrated ;  source create_project.tcl
# Expects this layout:   integrated/create_project.tcl, integrated/camera.xdc, integrated/rtl/*.v|*.vh|*.mem

set origin [file normalize [file dirname [info script]]]

create_project snn_camera_fpga $origin/vivado_project -part xc7a35tcpg236-1 -force

# design sources: Verilog, include file, weight files (all referenced in place, not copied)
add_files -norecurse [glob $origin/rtl/*.v]
add_files -norecurse $origin/rtl/params.vh
set_property file_type {Verilog Header} [get_files params.vh]
set_property include_dirs [list $origin/rtl] [get_filesets sources_1]
# make sure params.vh is always found by the include in snn_core.v
add_files -norecurse [list $origin/rtl/w1.mem $origin/rtl/w2.mem]

# the only constraints file
add_files -fileset constrs_1 -norecurse $origin/camera.xdc

set_property top top_snn_cam [current_fileset]
update_compile_order -fileset sources_1

puts "Project created. Next: Run Synthesis, Run Implementation, Generate Bitstream."
