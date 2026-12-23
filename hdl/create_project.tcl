# create_project.tcl - creates the Vivado project automatically
#
# How to use: in Vivado open the menu  Tools > Run Tcl Script...  and pick this file.
#   (or from a terminal:  vivado -mode batch -source create_project.tcl)
#
# The board is the Nexys A7-100T. If you have the Nexys A7-50T, change the
# part below to:  xc7a50ticsg324-1L

set here [file dirname [file normalize [info script]]]

create_project sound_captions $here/../vivado -part xc7a100tcsg324-1 -force

# Verilog source files
add_files [glob $here/*.v]

# memory files (neural network weights and the screen font)
add_files [glob $here/mem/*.mem]

# header with HIDDEN_SHIFT (written by python/train.py)
add_files $here/mem/network_params.vh
set_property file_type {Verilog Header} [get_files network_params.vh]

# pin list
add_files -fileset constrs_1 $here/nexys_a7.xdc

set_property top top [current_fileset]
update_compile_order -fileset sources_1

puts "Project created. Now click 'Generate Bitstream'."
