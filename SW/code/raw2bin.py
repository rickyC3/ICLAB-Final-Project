"""
raw2bin.py — 把 CR2 原始檔轉成硬體用的二進位文字檔（只解碼、裁切、轉格式，不做任何影像處理）

  * 從有效區正中央裁出 1024×1024（可用 --size 改）
  * 起點自動對齊，使左上角第一個像素一定是 R
  * 天體照片、暗場、平場、偏壓都用「同一個」感測器位置裁切
    （暗場和平場的雜訊、暗角是固定在感測器上的，位置必須一致）
  * 每張輸出一個檔案，每行一個像素，由左到右、由上到下

需要：pip install rawpy numpy

範例（Windows，在「小紅貓」資料夾的上一層）：
  python raw2bin.py --light 小紅貓/_MG_5537.CR2 ^
                    --dark  小紅貓/_MG_5765.CR2 ^
                    --flat  小紅貓/_MG_5790.CR2 ^
                    --bias  小紅貓/_MG_5820.CR2 ^
                    --out   bin_out

輸出：
  bin_out/light_0.dat、dark_0.dat、flat_0.dat、bias_0.dat …
  bin_out/info.txt   裁切位置、黑電平、白平衡、曝光等資訊

格式（--fmt）：
  bin  每行 16 個 0/1，給 Verilog $readmemb（預設）
  hex  每行 4 位十六進位，給 $readmemh
  raw  純二進位 uint16 little-endian，每像素 2 bytes
"""
import argparse, glob, os, sys
import numpy as np

try:
    import rawpy
except ImportError:
    sys.exit("請先安裝 rawpy：pip install rawpy")


def expand(items):
    out = []
    for p in items or []:
        hit = sorted(glob.glob(p))
        out += hit if hit else [p]
    return out


def crop_origin(colors, size):
    """有效區正中央、且左上角為 R（顏色索引 0）的起點"""
    H, W = colors.shape
    if size > H or size > W:
        sys.exit(f"裁切大小 {size} 超過影像 {W}×{H}")
    y0, x0 = (H - size) // 2, (W - size) // 2 # find central crop begining point (left-up)
    for dy in (0, 1):
        for dx in (0, 1):
            y, x = y0 + dy, x0 + dx
            if colors[y, x] == 0 and y + size <= H and x + size <= W: # colors[y, x] == 0 --> means the idx is R
                return y, x
    sys.exit("找不到左上角為 R 的起點")


def save(path, data, fmt):
    flat = data.astype(np.uint16).reshape(-1)
    if fmt == "raw":
        flat.astype("<u2").tofile(path) # each pixel use 2 bytes --> 16 bits
    elif fmt == "hex":
        np.savetxt(path, flat, fmt="%04X")
    else:
        with open(path, "w") as f:
            f.writelines(f"{v:016b}\n" for v in flat.tolist())


def main():
    ap = argparse.ArgumentParser(description="CR2 → 硬體用二進位檔")
    ap.add_argument("--light", nargs="*", default=[], help="天體照片")
    ap.add_argument("--dark", nargs="*", default=[], help="暗場")
    ap.add_argument("--flat", nargs="*", default=[], help="平場")
    ap.add_argument("--bias", nargs="*", default=[], help="偏壓幀（平場暗場）")
    ap.add_argument("--size", type=int, default=1024, help="裁切邊長（預設 1024）")
    ap.add_argument("--fmt", choices=["bin", "hex", "raw"], default="bin")
    ap.add_argument("--out", default="bin_out")
    args = ap.parse_args()

    groups = [(k, expand(getattr(args, k))) for k in ("light", "dark", "flat", "bias")]
    if not any(files for _, files in groups):
        sys.exit("至少要給一個檔案，例如 --light xxx.CR2")
    os.makedirs(args.out, exist_ok=True)
    ext = ".bin" if args.fmt == "raw" else ".dat"

    origin, ref_shape = None, None
    lines = []
    for kind, files in groups:
        for i, path in enumerate(files):
            with rawpy.imread(path) as r:
                # 一定要 .copy()：rawpy 回傳的陣列直接指向內部記憶體，關檔後就失效
                vis = r.raw_image_visible.copy() # RGB data
                colors = r.raw_colors_visible.copy() # RGB pattern/mask
                if origin is None:                       # 第一張決定裁切位置，其餘沿用
                    origin, ref_shape = crop_origin(colors, args.size), vis.shape
                    y, x = origin
                    pat = "".join("RGBG"[c] for c in colors[y:y + 2, x:x + 2].reshape(-1))
                    lines += [f"有效區大小      {vis.shape[1]} x {vis.shape[0]}",
                              f"裁切起點 (y,x)  {y}, {x}",
                              f"裁切大小        {args.size} x {args.size}",
                              f"左上 2x2 排列   {pat}",
                              f"黑電平          {list(r.black_level_per_channel)}",
                              f"飽和值          {r.white_level}",
                              f"相機白平衡      {[round(float(v), 4) for v in r.camera_whitebalance]}",
                              f"格式            {args.fmt}（每像素 16 bit，由左到右、由上到下）", ""]
                if vis.shape != ref_shape:
                    sys.exit(f"{path} 的尺寸 {vis.shape} 和第一張不同，不能共用裁切位置")
                y, x = origin
                data = vis[y:y + args.size, x:x + args.size]
                name = f"{kind}_{i}{ext}"
                save(os.path.join(args.out, name), data, args.fmt)
            msg = (f"{name:12s} ← {os.path.basename(path)}  "
                   f"最小 {int(data.min())}  中位數 {int(np.median(data))}  最大 {int(data.max())}")
            print(msg); lines.append(msg)

    with open(os.path.join(args.out, "info.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")
    print("完成，輸出在", args.out)


if __name__ == "__main__":
    main()
