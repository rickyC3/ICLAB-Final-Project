#!/bin/bash
# MASTER + CORRECT 1024x1024 模擬（在 hw/sim/cal 底下執行：bash sim_cal.sh 或 ./sim_cal.sh）
# 校正幀張數預設 5；照片 1 張
cd "$(dirname "$0")"

N_CAL=${N_CAL:-5}
N_LIGHT=${N_LIGHT:-1}

# 檢查 pat/ 檔案齊不齊
missing=0
for name in bias dark flat; do
    for ((i = 0; i < N_CAL; i++)); do
        [ -f pat/${name}_${i}.dat ] || { echo "缺少 pat/${name}_${i}.dat"; missing=1; }
    done
done
for ((i = 0; i < N_LIGHT; i++)); do
    [ -f pat/light_${i}.dat ] || { echo "缺少 pat/light_${i}.dat"; missing=1; }
    [ -f pat/light_corr_${i}.dat ] || { echo "缺少 pat/light_corr_${i}.dat"; missing=1; }
done
for name in master_bias master_dark master_flat_raw master_flat gain; do
    [ -f pat/${name}.dat ] || { echo "缺少 pat/${name}.dat"; missing=1; }
done
if [ $missing -ne 0 ]; then
    echo "pat/ 檔案不齊，停止模擬"
    exit 1
fi

vcs -R +v2k -full64 -f sim_cal.f -debug_access+all \
    +define+IMG_W=1024 +define+IMG_H=1024 +define+N_CAL=${N_CAL} +define+N_LIGHT=${N_LIGHT} \
    -l vcs_CAL.log

# 其他選項（加在 vcs 那行）：
#   +define+PAT_HEX     pattern 是 hex 格式
#   +define+FSDB        存波形（1024x1024 很大）
