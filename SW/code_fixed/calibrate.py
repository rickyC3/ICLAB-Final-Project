"""
calibrate.py — 暗場、平場校正（定點數版，與硬體逐位元一致）

 1  主偏壓      mbias = N_CAL 張偏壓逐像素中位數                   16 bit
 2  主暗場      mdark = N_CAL 張暗場逐像素中位數                   16 bit
 3  平場扣偏壓  fc_i  = max(flat_i − mbias, 0)                    16 bit
 4  每張歸一化  m_c   = 分色總和 >> 18 (R,B) / >> 19 (G)
                inv_c = 2^30 // m_c                     （每張只有 3 次除法）
                nf_i  = sat16((fc_i × inv_c + 2^15) >> 16)          Q2.14
 5  主平場      mf    = N_CAL 張 nf 逐像素中位數                     Q2.14
    中位數：奇數張取正中間，偶數張取中間兩個 (a + b) >> 1
 6  再歸一化    m2_c  = 分色平均（右移）
                inv2_c= 2^28 // m2_c
                fhat  = sat16((mf × inv2_c + 2^13) >> 14)           Q2.14
 7  增益        gain  = fhat > 0 ? sat16((2^28 + fhat/2) // fhat) : 65535    Q2.14
                                                        （唯一的逐像素除法）
 8  校正        sub   = max(light − mdark, 0)
                cal   = sat16((sub × gain + 2^13) >> 14)             16 bit
"""
import os

import numpy as np

from utils import (HALF, Q, U16, channel_means, list_files, median_even, per_channel,
                   print_stats, read_batch, read_dat, sat16, write_dat)

IN_DIR = r"C:\Users\user\Desktop\ICLAB\Final_Project\M31_bin"
OUT_DIR = r"../data/calibrate"        # 主暗場、主偏壓、主平場（再歸一化前 raw、後）、增益
LIGHT_OUT = r"../data/light_correct"  # 校正後的照片（給 DPC）
N_CAL = 5                             # bias、dark、flat 各用前 N_CAL 張（要和硬體 CAL 的 N_CAL 相同）


def read_first(dir_path, name, n=N_CAL):
    """只讀前 n 張（編號 0 ~ n-1），不夠就報錯"""
    files = list_files(dir_path, name)
    if len(files) < n:
        raise ValueError(f"{name} 只有 {len(files)} 張，需要 {n} 張")
    print(f"讀取 {name}：{n} 張（共 {len(files)} 張）")
    return np.stack([read_dat(f) for f in files[:n]])


def main():
    bias = read_first(IN_DIR, "bias")
    dark = read_first(IN_DIR, "dark")
    flat = read_first(IN_DIR, "flat")
    light = read_batch(IN_DIR, "light")

    # 1、2：主偏壓、主暗場
    mbias = median_even(bias)
    mdark = median_even(dark)
    print_stats("主偏壓", mbias)
    print_stats("主暗場", mdark)

    # 3、4：每張平場扣偏壓、各自分色歸一化
    nf = []
    for i, f in enumerate(flat):
        fc = np.maximum(f - mbias, 0)
        m = channel_means(fc)
        inv = [(1 << 30) // max(v, 1) for v in m]
        nf.append(sat16((fc * per_channel(inv) + (1 << 15)) >> 16))
        print(f"  flat_{i}：分色平均 R/G/B = {m}")
    nf = np.stack(nf)

    # 5、6：主平場、再歸一化
    mf = median_even(nf)
    m2 = channel_means(mf)
    inv2 = [(1 << 28) // max(v, 1) for v in m2]
    fhat = sat16((mf * per_channel(inv2) + HALF) >> Q)
    print(f"主平場分色平均（Q2.14）R/G/B = {m2}")
    print_stats("歸一化平場 F̂（Q2.14）", fhat)

    # 7：增益
    gain = np.where(fhat > 0, sat16(((1 << 28) + fhat // 2) // np.maximum(fhat, 1)), U16)
    print(f"增益範圍 {gain.min() / 16384:.3f} ~ {gain.max() / 16384:.3f}，"
          f"截在上限的像素 {int((gain == U16).sum())} 個")

    for name, arr in [("master_bias", mbias), ("master_dark", mdark), ("master_flat_raw", mf),
                      ("master_flat", fhat), ("gain", gain)]:
        write_dat(os.path.join(OUT_DIR, f"{name}.dat"), arr, 16)

    # 8：校正每張照片
    for i, l in enumerate(light):
        sub = np.maximum(l - mdark, 0)
        cal = sat16((sub * gain + HALF) >> Q)
        write_dat(os.path.join(LIGHT_OUT, f"light_corr_{i}.dat"), cal, 16)
        print(f"  light_corr_{i}：負數截 0 的像素 {int((l < mdark).sum())} 個，"
              f"飽和 {int((cal == U16).sum())} 個")
    print_stats("校正後 light_corr_0", sat16((np.maximum(light[0] - mdark, 0) * gain + HALF) >> Q))
    print("校正完成")


if __name__ == "__main__":
    main()