// testbench
./test_top.v

// top
../hdl/ASTRO_TOP.v

// stages: for each stage keep exactly ONE line uncommented
//         the real module, or its stub (empty module, only for compiling)
// ../hdl/DIV.v
// ../hdl/MASTER.v
../hdl/stub/MASTER_stub.v
// ../hdl/CORRECT.v
../hdl/stub/CORRECT_stub.v
// ../hdl/DPC.v
../hdl/stub/DPC_stub.v
// ../hdl/DEMOSAIC.v
../hdl/stub/DEMOSAIC_stub.v
// ../hdl/WB.v
../hdl/stub/WB_stub.v
// ../hdl/TONEMAP.v
../hdl/stub/TONEMAP_stub.v
