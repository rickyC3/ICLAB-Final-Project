"""
Demosaic.py — 雙線性去馬賽克（RGGB，定點數版）

  中心      R              G                B
  R      自己          上下左右和 >> 2    四斜角和 >> 2
  B      四斜角和 >> 2  上下左右和 >> 2    自己
  Gr     左右和 >> 1    自己               上下和 >> 1
  Gb     上下和 >> 1    自己               左右和 >> 1
右移一律無條件捨去；邊界鏡射。輸入 16 bit Bayer，輸出 R/G/B 各一個 16 bit 檔。
"""
import os

import numpy as np

from utils import list_files, print_stats, read_dat, write_dat

IN_DIR = r"../data/DPC_fix"
OUT_DIR = r"../data/Demosaic"


def bilinear_demosaic(raw):
    raw = raw.astype(np.int64)
    h, w = raw.shape
    p = np.pad(raw, 1, mode="reflect")
    c = lambda dy, dx: p[1 + dy:1 + dy + h, 1 + dx:1 + dx + w]

    cross = (c(-1, 0) + c(1, 0) + c(0, -1) + c(0, 1)) >> 2
    diag = (c(-1, -1) + c(-1, 1) + c(1, -1) + c(1, 1)) >> 2
    horz = (c(0, -1) + c(0, 1)) >> 1
    vert = (c(-1, 0) + c(1, 0)) >> 1

    yy = (np.arange(h) % 2)[:, None]
    xx = (np.arange(w) % 2)[None, :]
    is_r = (yy == 0) & (xx == 0)
    is_b = (yy == 1) & (xx == 1)
    is_gr = (yy == 0) & (xx == 1)
    is_gb = (yy == 1) & (xx == 0)

    R = np.select([is_r, is_b, is_gr, is_gb], [raw, diag, horz, vert])
    G = np.where(is_r | is_b, cross, raw)
    B = np.select([is_b, is_r, is_gr, is_gb], [raw, diag, vert, horz])
    return np.stack([R, G, B], axis=-1)


def main():
    for i, f in enumerate(list_files(IN_DIR, "light")):
        rgb = bilinear_demosaic(read_dat(f))
        for ch, name in enumerate("RGB"):
            write_dat(os.path.join(OUT_DIR, f"light_{i}_{name}.dat"), rgb[..., ch], 16)
        print(f"light_{i} 完成")
        if i == 0:
            for ch, name in enumerate("RGB"):
                print_stats(f"Demosaic light_0 {name}", rgb[..., ch])


if __name__ == "__main__":
    main()
