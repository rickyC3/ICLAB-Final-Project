#!/bin/csh
# ==================================================================================
#  sim.sh : run the ASTRO_TOP testbench (test_top.v)
#  Usage  : 1. uncomment the options you need in OPT
#           2. uncomment ONE test line below (keep the others commented)
#           3. cd sim ; source sim.sh        (csh / tcsh syntax)
# ==================================================================================

# ---------- Extra options (any combination; uncomment to enable) ----------
set OPT = ""
# set OPT = "$OPT +define+DUMP"                # dump fsdb waveform (very large for 1024x1024)
# set OPT = "$OPT +define+CHECK_FHAT"          # MASTER: also compare region 16 (FHAT)
# set OPT = "$OPT +define+N_CAL=5"             # number of bias / dark / flat frames (default 5)
# set OPT = "$OPT +define+DPC_TH=160"          # bad pixel threshold (default 160)
# set OPT = "$OPT +define+ERR_SHOW=50"         # errors printed per region (default 10)
# set OPT = "$OPT +define+MAX_CYCLE=500000000" # timeout in cycles (default 300000000)

# ---------- Single-stage tests ----------
vcs -R +v2k -full64 -f sim.f -debug_access+all +define+TEST_MASTER  $OPT -l vcs_MASTER.log
# vcs -R +v2k -full64 -f sim.f -debug_access+all +define+TEST_CORRECT $OPT -l vcs_CORRECT.log
# vcs -R +v2k -full64 -f sim.f -debug_access+all +define+TEST_DPC     $OPT -l vcs_DPC.log
# vcs -R +v2k -full64 -f sim.f -debug_access+all +define+TEST_DEMO    $OPT -l vcs_DEMO.log
# vcs -R +v2k -full64 -f sim.f -debug_access+all +define+TEST_WB      $OPT -l vcs_WB.log
# vcs -R +v2k -full64 -f sim.f -debug_access+all +define+TEST_TONE    $OPT -l vcs_TONE.log

# ---------- Whole pipeline ----------
# vcs -R +v2k -full64 -f sim.f -debug_access+all +define+TEST_ALL     $OPT -l vcs_ALL.log
