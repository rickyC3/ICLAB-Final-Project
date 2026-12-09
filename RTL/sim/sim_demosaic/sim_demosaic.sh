#!/bin/bash
# DEMOSAIC 1024x1024 模擬（在 hw/sim/demosaic 底下執行：bash sim_demosaic.sh）
cd "$(dirname "$0")"

N_LIGHT=${N_LIGHT:-1}

# 檢查 pat/ 檔案齊不齊
missing=0
for ((i = 0; i < N_LIGHT; i++)); do
    for f in dpc_${i} demo_${i}_R demo_${i}_G demo_${i}_B; do
        [ -f pat/${f}.dat ] || { echo "缺少 pat/${f}.dat"; missing=1; }
    done
done
if [ $missing -ne 0 ]; then
    echo "pat/ 檔案不齊，停止模擬"
    exit 1
fi

vcs -R +v2k -full64 -f sim_demosaic.f -debug_access+all \
    +define+IMG_W=1024 +define+IMG_H=1024 +define+N_LIGHT=${N_LIGHT} \
    -l vcs_DEMOSAIC.log

# 其他選項（加在 vcs 那行）：
#   +define+PAT_HEX     pattern 是 hex 格式
#   +define+FSDB        存波形（1024x1024 很大）
