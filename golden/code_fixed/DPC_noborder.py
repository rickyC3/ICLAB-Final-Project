"""
DPC.py — 壞點移除（定點數版）

每個 Bayer 平面（R / Gr / Gb / B）分開：
  熱點：中心 > 同色 8 鄰居最大值 + T，且緊鄰 8 像素（不分顏色）最大值 < 中心 >> 2
  冷點：中心 < 同色 8 鄰居最小值 − T
  取代：同色 8 鄰居排序後 (第 4 小 + 第 5 小) >> 1
邊界：湊不齊 5×5 的像素（最外 2 行、2 列）不判斷，直接輸出原值；
      MIRROR = True 時改回舊的鏡射做法。輸入輸出 16 bit。
"""
import os

import numpy as np

from utils import list_files, print_stats, read_dat, write_dat

IN_DIR = r"../data/light_correct"
OUT_DIR = r"../data/DPC_fix"
THRESHOLD = 160
MIRROR = False      # False：邊界照抄；True：舊版鏡射


def neighbors8(img):
    p = np.pad(img, 1, mode="reflect")
    h, w = img.shape
    return np.stack([p[1 + dy:1 + dy + h, 1 + dx:1 + dx + w]
                     for dy in (-1, 0, 1) for dx in (-1, 0, 1) if (dy, dx) != (0, 0)])


def defective_pixel_correction(raw, threshold=THRESHOLD, mirror=MIRROR):
    raw = raw.astype(np.int64)
    out = raw.copy()
    isolated = neighbors8(raw).max(axis=0) < (raw >> 2)
    n_hot = n_cold = 0
    for y, x in [(0, 0), (0, 1), (1, 0), (1, 1)]:
        ch = raw[y::2, x::2]
        nb = neighbors8(ch)
        hot = (ch > nb.max(axis=0) + threshold) & isolated[y::2, x::2]
        cold = ch < nb.min(axis=0) - threshold
        if not mirror:
            # 平面的第一/最後一行、列 = 原圖最外 2 行、2 列（湊不齊 5×5）
            # 內部像素用不到鏡射值，結果和鏡射版完全相同
            inner = np.zeros(ch.shape, dtype=bool)
            inner[1:-1, 1:-1] = True
            hot &= inner
            cold &= inner
        s = np.sort(nb, axis=0)
        out[y::2, x::2] = np.where(hot | cold, (s[3] + s[4]) >> 1, ch)
        n_hot += int(hot.sum())
        n_cold += int(cold.sum())
    return out, n_hot, n_cold


def main():
    for i, f in enumerate(list_files(IN_DIR, "light_corr")):
        res, n_hot, n_cold = defective_pixel_correction(read_dat(f))
        write_dat(os.path.join(OUT_DIR, f"light_{i}.dat"), res, 16)
        print(f"light_{i}：熱點 {n_hot}，冷點 {n_cold}")
    print_stats("DPC 後 light_0", res if i == 0 else read_dat(os.path.join(OUT_DIR, "light_0.dat")))


if __name__ == "__main__":
    main()
