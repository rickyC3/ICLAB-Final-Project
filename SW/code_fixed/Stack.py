"""
Stack.py — 星點對齊 + 疊圖（定點數版，硬體 golden model）

輸入：DPC 後的 Bayer 影像（../data/DPC_fix/light_k.dat），取前 N_STACK 張
流程（每張照片）：
 1  亮度圖    L(y,x) = 2×2 同一格的 R+Gr+Gb+B          512 × 512，18 bit
              → 位移以 L 的 1 格 = Bayer 2 像素為單位，自動是偶數，RGGB 不會錯位
 2  背景      bg  = sum(L) >> 18                        （512×512 = 2^18，右移即平均）
 3  星點      候選 = L > bg + STAR_TH，且是 3×3 局部最大
              平手規則：比「掃描順序在前」的 4 個鄰居嚴格大，比「在後」的 4 個 ≥
              （同亮度的一塊只會留下最先掃到的那個）；最外 1 圈不判斷
 4  星點表    N_STAR 個位置，依掃描順序處理候選：
              表沒滿就放進去；滿了就找最暗的一格（同亮度取編號小的），
              新星比它亮（嚴格大於）才取代
 5  投票      和「上一張」的星點表兩兩配對：d = 本張座標 − 上一張座標，
              |dy|、|dx| ≤ SR 才投票到 (2SR+1)² 的直方圖
              票最多的格子 = 這一張相對上一張的位移（平手取 dy 小、再 dx 小的）
              最高票 < MIN_VOTES 就當作沒移動
 6  累計位移  shift_k = shift_{k-1} + d_k（相對第 0 張）
 7  對齊累加  acc(y,x) += frame_k(y + 2·shift_y, x + 2·shift_x)
              超出邊界（平移後沒資料）依 BORDER：
                "ref"   改加第 0 張的 frame_0(y,x)
                "count" 不加，另外記錄這個位置有幾張有資料 cnt(y,x)
 8  平均      "ref"   out = acc >> log2(N_STACK)
              "count" out = min((acc × RECIP[cnt] + 2^15) >> 16, 65535)，RECIP[c] = round(2^16 / c)

輸出（OUT_DIR）：
  light_0.dat        對齊疊圖結果（給 Demosaic：把 Demosaic.py 的 IN_DIR 改成 ../data/stack）
  noalign_0.dat      不對齊直接平均（比較用）
  stars_k.dat        每張的星點表，N_STAR 行 × 36 bit：{y[8:0], x[8:0], peak[17:0]}，空格為 0
  align_info.txt     每張的背景、候選數、位移、票數

用法：python Stack.py
      python Stack.py --selftest     用第 0 張做出已知位移的假影像，檢查位移是否完全找對
"""
import argparse
import os

import numpy as np

from utils import H, W, U16, list_files, print_stats, read_dat, write_dat

IN_DIR = r"../data/DPC_fix"
OUT_DIR = r"../data/stack"
N_STACK = 8          # 疊幾張（2 的冪次）
N_STAR = 16          # 每張保留幾顆星
STAR_TH = 2000       # 星點門檻 = 背景 + STAR_TH（亮度圖單位，4 個像素的和）
SR = 8               # 每張相對上一張的搜尋半徑（亮度圖單位，= Bayer 16 像素）
MIN_VOTES = 3        # 最高票低於這個就當作沒移動
BORDER = "ref"       # 平移後沒資料的邊緣怎麼補：
                     #   "ref"   用第 0 張同位置的值（仍是 N 張相加 >> log2N，不用除法）
                     #   "count" 只平均有資料的張數：(acc × RECIP[張數] + 2^15) >> 16，RECIP 查表 N+1 項

LH, LW = H // 2, W // 2


# ------------------------------------------------------------ 1、2、3、4：星點
def bin2x2(raw):
    return raw[0::2, 0::2] + raw[0::2, 1::2] + raw[1::2, 0::2] + raw[1::2, 1::2]


def detect_stars(lum, th=STAR_TH, n=N_STAR):
    """回傳 (背景, 候選數, 星點表 [(y, x, peak), ...])"""
    shift = (LH * LW).bit_length() - 1
    if 1 << shift != LH * LW:
        raise ValueError("亮度圖像素數要是 2 的冪次")
    bg = int(lum.sum()) >> shift

    c = lum[1:-1, 1:-1]
    nb = lambda dy, dx: lum[1 + dy:LH - 1 + dy, 1 + dx:LW - 1 + dx]
    m = c > bg + th
    for dy, dx in [(-1, -1), (-1, 0), (-1, 1), (0, -1)]:     # 掃描順序在前
        m &= c > nb(dy, dx)
    for dy, dx in [(0, 1), (1, -1), (1, 0), (1, 1)]:         # 掃描順序在後
        m &= c >= nb(dy, dx)
    ys, xs = np.nonzero(m)                                   # 逐行掃描的順序
    ys, xs = ys + 1, xs + 1

    table = []
    for y, x in zip(ys.tolist(), xs.tolist()):
        p = int(lum[y, x])
        if len(table) < n:
            table.append((y, x, p))
        else:
            j = min(range(n), key=lambda t: (table[t][2], t))  # 最暗、同亮度取編號小
            if p > table[j][2]:
                table[j] = (y, x, p)
    return bg, len(ys), table


# ------------------------------------------------------------ 5：投票
def vote(prev, cur, sr=SR):
    """回傳 (dy, dx, 最高票數)：cur 的星 = prev 的星 + (dy, dx)"""
    hist = np.zeros((2 * sr + 1, 2 * sr + 1), dtype=np.int64)
    for py, px, _ in prev:
        for cy, cx, _ in cur:
            dy, dx = cy - py, cx - px
            if abs(dy) <= sr and abs(dx) <= sr:
                hist[dy + sr, dx + sr] += 1
    k = int(np.argmax(hist))                                 # 平手取第一個（dy 小、再 dx 小）
    return k // (2 * sr + 1) - sr, k % (2 * sr + 1) - sr, int(hist.max())


# ------------------------------------------------------------ 7：對齊取值
def shift_frame(raw, sy, sx):
    """aligned(y,x) = raw(y + 2sy, x + 2sx)，超出邊界取同顏色最近的像素（只給自我測試造假影像用）"""
    yy = np.arange(H) + 2 * sy
    xx = np.arange(W) + 2 * sx
    yy = np.where(yy < 0, yy & 1, np.where(yy > H - 1, H - 2 + (yy & 1), yy))
    xx = np.where(xx < 0, xx & 1, np.where(xx > W - 1, W - 2 + (xx & 1), xx))
    return raw[yy[:, None], xx[None, :]]


def valid_mask(sy, sx):
    """(y + 2sy, x + 2sx) 有落在影像內的位置 = True"""
    yy = np.arange(H) + 2 * sy
    xx = np.arange(W) + 2 * sx
    return ((yy >= 0) & (yy < H))[:, None] & ((xx >= 0) & (xx < W))[None, :]


def recip_lut(n):
    """RECIP[c] = round(2^16 / c)，c = 1..n（硬體查表，取代除法）"""
    return np.array([0] + [((1 << 16) + c // 2) // c for c in range(1, n + 1)], dtype=np.int64)


def pack_stars(table, n=N_STAR):
    v = [(y << 27) | (x << 18) | p for y, x, p in table]
    return np.array(v + [0] * (n - len(v)), dtype=np.int64)


# ------------------------------------------------------------ 整體流程
def run(frames):
    """frames：N_STACK 張 Bayer 影像。回傳 (對齊疊圖, 不對齊平均, 每張資訊)"""
    n = len(frames)
    log2n = n.bit_length() - 1
    if 1 << log2n != n:
        raise ValueError(f"N_STACK = {n} 不是 2 的冪次")
    acc = np.zeros((H, W), dtype=np.int64)
    cnt = np.zeros((H, W), dtype=np.int64)
    acc_plain = np.zeros((H, W), dtype=np.int64)
    ref = frames[0].astype(np.int64)
    sy = sx = 0
    prev = None
    info = []
    for k, raw in enumerate(frames):
        raw = raw.astype(np.int64)
        bg, ncand, table = detect_stars(bin2x2(raw))
        if len(table) < N_STAR:
            print(f"  警告：light_{k} 只找到 {len(table)} 顆星（候選 {ncand}），可以調低 STAR_TH")
        dy = dx = votes = 0
        if prev is not None:
            dy, dx, votes = vote(prev, table)
            if votes < MIN_VOTES:
                print(f"  警告：light_{k} 最高票只有 {votes}，當作沒移動")
                dy = dx = 0
        sy, sx = sy + dy, sx + dx
        ok = valid_mask(sy, sx)
        val = shift_frame(raw, sy, sx)
        if BORDER == "ref":
            acc += np.where(ok, val, ref)          # 沒資料就用第 0 張同位置的值
        else:
            acc += np.where(ok, val, 0)            # 沒資料就不加，另外計數
            cnt += ok
        acc_plain += raw
        prev = table
        info.append(dict(k=k, bg=bg, ncand=ncand, table=table, d=(dy, dx), votes=votes, shift=(sy, sx)))
        print(f"  light_{k}：背景 {bg}，候選 {ncand}，相對上一張 ({dy:+d}, {dx:+d})，"
              f"票數 {votes}，累計位移 ({sy:+d}, {sx:+d}) = Bayer ({2 * sy:+d}, {2 * sx:+d})")
    if BORDER == "ref":
        out = acc >> log2n
    else:
        out = np.minimum((acc * recip_lut(n)[cnt] + (1 << 15)) >> 16, U16)
    return out, acc_plain >> log2n, info


def bg_noise(img):
    """背景雜訊（中央區域、G 平面，MAD × 1.4826）"""
    g = img[H // 4:3 * H // 4:2, W // 4 + 1:3 * W // 4:2].astype(np.float64)
    return 1.4826 * np.median(np.abs(g - np.median(g)))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--selftest", action="store_true")
    args = ap.parse_args()

    files = list_files(IN_DIR, "light")
    if args.selftest:
        base = read_dat(files[0])
        rng = np.random.default_rng(1)
        steps = rng.integers(-2, 3, size=(N_STACK, 2))
        steps[0] = 0
        true = np.cumsum(steps, axis=0)
        frames = []
        for ty, tx in true:
            f = shift_frame(base, -int(ty), -int(tx)) + rng.normal(0, 20, (H, W))
            frames.append(np.clip(np.round(f), 0, U16).astype(np.int64))
        print(f"自我測試：以 {os.path.basename(files[0])} 做出 {N_STACK} 張已知位移的影像")
        _, _, info = run(frames)
        got = np.array([d["shift"] for d in info])
        ok = (got == true).all()
        print("真實位移：", true.tolist())
        print("找到位移：", got.tolist())
        print("結果：", "全部正確" if ok else "有錯！")
        return

    if len(files) < N_STACK:
        raise ValueError(f"{IN_DIR} 只有 {len(files)} 張，需要 {N_STACK} 張")
    print(f"讀取 {N_STACK} 張（共 {len(files)} 張）")
    frames = [read_dat(f) for f in files[:N_STACK]]
    out, plain, info = run(frames)

    os.makedirs(OUT_DIR, exist_ok=True)
    write_dat(os.path.join(OUT_DIR, "light_0.dat"), out, 16)
    write_dat(os.path.join(OUT_DIR, "noalign_0.dat"), plain, 16)
    for d in info:
        write_dat(os.path.join(OUT_DIR, f"stars_{d['k']}.dat"), pack_stars(d["table"]), 36)
    with open(os.path.join(OUT_DIR, "align_info.txt"), "w", encoding="utf-8") as f:
        f.write(f"N_STACK={N_STACK} N_STAR={N_STAR} STAR_TH={STAR_TH} SR={SR} MIN_VOTES={MIN_VOTES}\n")
        f.write("k, bg, 候選數, 相對上一張 dy, dx, 票數, 累計 dy, dx（亮度圖單位；Bayer 要 ×2）\n")
        for d in info:
            f.write(f"{d['k']}, {d['bg']}, {d['ncand']}, {d['d'][0]}, {d['d'][1]}, {d['votes']}, "
                    f"{d['shift'][0]}, {d['shift'][1]}\n")

    print_stats("對齊疊圖", out)
    n1, n2, n3 = bg_noise(frames[0]), bg_noise(plain), bg_noise(out)
    print(f"背景雜訊：單張 {n1:.1f}、不對齊平均 {n2:.1f}、對齊疊圖 {n3:.1f}"
          f"（理想值 {n1 / np.sqrt(N_STACK):.1f}）")
    print(f"輸出到 {OUT_DIR}；Demosaic.py 的 IN_DIR 改成 ../data/stack 即可接下去")


if __name__ == "__main__":
    main()
