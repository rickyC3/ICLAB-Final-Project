"""
utils.py — 定點數管線共用工具

介面格式（所有 .dat）：每行一個像素，固定位數的 0/1（給 $readmemb），逐行掃描
  16 bit：原始資料、主暗場、主偏壓、Q2.14 的歸一化平場與增益、各級影像
   8 bit：最終 RGB888
Q2.14：16 bit 無號，值 = 整數 / 16384，範圍 0 ~ 3.99994
"""
import glob
import os
import re

import numpy as np

H = W = 1024
Q = 14
ONE = 1 << Q          # 1.0 的 Q2.14 表示 = 16384
HALF = 1 << (Q - 1)   # 四捨五入用
U16 = 65535


# ------------------------------------------------------------ 讀寫
def read_dat(path, shape=(H, W)):
    """讀固定位數的二進位文字檔，回傳 int64 陣列（自動判斷位數）"""
    with open(path, "rb") as f:
        tok = f.read().split()
    if len(tok) != shape[0] * shape[1]:
        raise ValueError(f"{path}: 預期 {shape[0] * shape[1]} 行，實際 {len(tok)} 行")
    bits = len(tok[0])
    a = np.frombuffer(b"".join(tok), dtype=np.uint8).reshape(-1, bits).astype(np.int64) - 48
    if a.min() < 0 or a.max() > 1:
        raise ValueError(f"{path}: 不是 0/1 格式")
    v = (a << np.arange(bits - 1, -1, -1)).sum(axis=1)
    return v.reshape(shape)


def write_dat(path, arr, bits=16):
    """寫成固定位數的二進位文字檔；超出範圍直接報錯（代表某一步沒有截斷）"""
    v = np.asarray(arr).reshape(-1).astype(np.int64)
    if v.min() < 0 or v.max() >= (1 << bits):
        raise ValueError(f"{path}: 數值 {v.min()}~{v.max()} 超出 {bits} bit")
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    out = np.empty((v.size, bits + 1), dtype=np.uint8)
    out[:, :bits] = ((v[:, None] >> np.arange(bits - 1, -1, -1)) & 1) + 48
    out[:, bits] = 10   # 換行
    with open(path, "wb") as f:
        f.write(out.tobytes())


def list_files(dir_path, name):
    """找 dir/name_*.dat 或 dir/name/name_*.dat，依編號排序（10 排在 9 後面）"""
    files = glob.glob(os.path.join(dir_path, f"{name}_*.dat")) or \
            glob.glob(os.path.join(dir_path, name, f"{name}_*.dat"))
    files = [f for f in files if re.search(rf"{name}_(\d+)\.dat$", f)]
    files.sort(key=lambda f: int(re.search(rf"{name}_(\d+)\.dat$", f).group(1)))
    if not files:
        raise FileNotFoundError(f"找不到 {name}_*.dat（在 {dir_path}）")
    return files


def read_batch(dir_path, name):
    files = list_files(dir_path, name)
    print(f"讀取 {name}：{len(files)} 張")
    return np.stack([read_dat(f) for f in files])


# ------------------------------------------------------------ 定點運算
def sat16(x):
    """飽和截斷到 0 ~ 65535"""
    return np.clip(x, 0, U16)


def median_even(stack):
    """多張逐像素中位數；偶數張取中間兩個 (a + b) >> 1"""
    s = np.sort(stack, axis=0)
    n = s.shape[0]
    return s[n // 2] if n % 2 else (s[n // 2 - 1] + s[n // 2]) >> 1


def channel_index(shape=(H, W)):
    """RGGB：0=R、1=G、2=B"""
    m = np.empty(shape, dtype=np.int64)
    m[0::2, 0::2] = 0
    m[0::2, 1::2] = 1
    m[1::2, 0::2] = 1
    m[1::2, 1::2] = 2
    return m


def channel_means(img):
    """分色平均：像素數是 2 的冪次，直接總和右移（R、B 各 2^18，G 2^19）"""
    ch = channel_index(img.shape)
    means = []
    for c in range(3):
        n = int((ch == c).sum())
        shift = n.bit_length() - 1
        if 1 << shift != n:
            raise ValueError("影像大小要讓每個顏色的像素數是 2 的冪次（例如 1024×1024）")
        means.append(int(img[ch == c].sum()) >> shift)
    return means


def per_channel(values, shape=(H, W)):
    """把 [R, G, B] 三個值展開成整張影像大小"""
    return np.array(values, dtype=np.int64)[channel_index(shape)]


# ------------------------------------------------------------ 統計
def print_stats(name, data):
    v = np.asarray(data).reshape(-1)
    p = np.percentile(v, [0, 1, 50, 99, 99.9, 100])
    print(f"[{name}] 最小 {p[0]:.0f}  1% {p[1]:.0f}  中位數 {p[2]:.0f}  "
          f"99% {p[3]:.0f}  99.9% {p[4]:.0f}  最大 {p[5]:.0f}")
