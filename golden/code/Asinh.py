"""
Asinh.py — 黑點扣除 + asinh 拉伸（定點數版）

  v   = clip(x − bp_c, 0, 16383)
  idx = v >> 6,  frac = v & 63
  out = lut[idx] + (((lut[idx+1] − lut[idx]) × frac) >> 6)          8 bit
  lut[i] = round(255 · asinh(min(64i, vmax) / beta) / asinh(vmax / beta)),  i = 0..256

參數由第一張決定、所有張共用：
  bp_c  每個顏色的中位數（天空背景）
  vmax  扣黑點後的 99.95 百分位數（對應 255）
  beta  拉伸強度，越小暗部越亮
硬體只需要 black_point.dat（3 × 16 bit）與 asinh_lut.dat（257 × 8 bit）。
"""
import os

import numpy as np
from PIL import Image

from utils import read_dat, write_dat

IN_DIR = r"../data/WB"
OUT_DIR = r"../data/output"
BETA = 40.0
PERCENTILE = 99.95
DOMAIN = 16383
STEP_BITS = 6
LUT_SIZE = (DOMAIN >> STEP_BITS) + 2      # 257


def load_rgb(i):
    return np.stack([read_dat(os.path.join(IN_DIR, f"light_{i}_{c}.dat")) for c in "RGB"], axis=-1)


def compute_params(img, beta=BETA, percentile=PERCENTILE):
    bp = [int(np.median(img[..., c])) for c in range(3)]
    v = np.clip(img - np.array(bp), 0, DOMAIN)
    vmax = max(int(np.percentile(v, percentile)), 64)
    xs = np.arange(LUT_SIZE, dtype=np.float64) * (1 << STEP_BITS)
    y = np.arcsinh(np.minimum(xs, vmax) / beta) / np.arcsinh(vmax / beta)
    lut = np.clip(np.round(y * 255), 0, 255).astype(np.int64)
    return bp, vmax, lut


def asinh_tonemap(img, bp, lut):
    v = np.clip(img.astype(np.int64) - np.array(bp), 0, DOMAIN)
    idx = v >> STEP_BITS
    frac = v & ((1 << STEP_BITS) - 1)
    return (lut[idx] + (((lut[idx + 1] - lut[idx]) * frac) >> STEP_BITS)).astype(np.uint8)


def main():
    first = load_rgb(0)
    bp, vmax, lut = compute_params(first)
    print(f"黑點 R/G/B = {bp}，vmax = {vmax}，beta = {BETA}")
    write_dat(os.path.join(OUT_DIR, "black_point.dat"), np.array(bp), 16)
    write_dat(os.path.join(OUT_DIR, "asinh_lut.dat"), lut, 8)
    with open(os.path.join(OUT_DIR, "asinh_params.txt"), "w") as f:
        f.write(f"black_point(R,G,B) = {bp}\nvmax = {vmax}\nbeta = {BETA}\n")

    i = 0
    while os.path.exists(os.path.join(IN_DIR, f"light_{i}_R.dat")):
        img = first if i == 0 else load_rgb(i)
        out = asinh_tonemap(img, bp, lut)
        Image.fromarray(out, mode="RGB").save(os.path.join(OUT_DIR, f"light_{i}.png"))
        for ch, name in enumerate("RGB"):
            write_dat(os.path.join(OUT_DIR, f"light_{i}_{name}.dat"), out[..., ch], 8)
        print(f"light_{i}.png 完成")
        i += 1


if __name__ == "__main__":
    main()
