"""
WB.py — 白平衡（定點數版）

  out_c = sat16((in_c × wb_c + 2^13) >> 14)，wb_c 為 Q2.14

係數來自相機的 as-shot 白平衡（raw2bin 的 info.txt「相機白平衡」那一行）：
  wb_c = round(16384 × cam_c / cam_G)
  M31（_MG_5495）：2085 / 1024 / 1533 → R 33360、G 16384、B 24528
  M42（_MG_5621）：2270 / 1024 / 1394 → R 36320、G 16384、B 22304
"""
import os

import numpy as np

from utils import HALF, ONE, Q, read_dat, sat16, write_dat

IN_DIR = r"../data/Demosaic"
OUT_DIR = r"../data/WB"
CAMERA_WB = (2085, 1024, 1533)       # 換目標時改這裡（M42 用 2270, 1024, 1394）


def wb_gains(cam=CAMERA_WB):
    return [int(round(ONE * v / cam[1])) for v in cam]


def white_balance(rgb, wbq):
    return sat16((rgb.astype(np.int64) * np.array(wbq, dtype=np.int64) + HALF) >> Q)


def main():
    wbq = wb_gains()
    print(f"白平衡 Q2.14：R {wbq[0]}、G {wbq[1]}、B {wbq[2]}")
    write_dat(os.path.join(OUT_DIR, "wb_gain.dat"), np.array(wbq), 16)

    i = 0
    while os.path.exists(os.path.join(IN_DIR, f"light_{i}_R.dat")):
        rgb = np.stack([read_dat(os.path.join(IN_DIR, f"light_{i}_{c}.dat")) for c in "RGB"], axis=-1)
        out = white_balance(rgb, wbq)
        for ch, name in enumerate("RGB"):
            write_dat(os.path.join(OUT_DIR, f"light_{i}_{name}.dat"), out[..., ch], 16)
        if i == 0:
            print("白平衡後 light_0 各色中位數：", [int(np.median(out[..., c])) for c in range(3)])
        print(f"light_{i} 完成")
        i += 1
    if i == 0:
        raise FileNotFoundError(f"{IN_DIR} 裡找不到 light_0_R.dat")


if __name__ == "__main__":
    main()
