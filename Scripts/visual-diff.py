#!/usr/bin/env python3
"""Zero-dependency Pixel-Wise Visual Differential Verifier (150 DPI PDF/Office/PNG -> Ink Coverage, RMSE, 8x8 SSIM)."""
import argparse, json, math, shutil, struct, subprocess, sys, tempfile, zlib
from pathlib import Path

OFFICE_EXTS = {".docx", ".xlsx", ".pptx", ".odt", ".ods", ".odp"}


def find_soffice() -> str:
    for c in ("libreoffice", "soffice", "/Applications/LibreOffice.app/Contents/MacOS/soffice"):
        p = shutil.which(c) or (c if Path(c).exists() else None)
        if p:
            return p
    raise RuntimeError("LibreOffice (soffice) not found for Office document conversion")


def rasterize(src: Path, work: Path, tag: str) -> list[Path]:
    ext = src.suffix.lower()
    if ext == ".png":
        return [src]
    pdf_path = src
    if ext in OFFICE_EXTS:
        out_dir = work / f"{tag}_pdf"
        out_dir.mkdir(parents=True, exist_ok=True)
        prof = f"file://{work}/{tag}_lo_profile"
        subprocess.run(
            [find_soffice(), f"-env:UserInstallation={prof}", "--headless", "--convert-to", "pdf", "--outdir", str(out_dir), str(src)],
            check=True,
            capture_output=True,
        )
        pdf_path = out_dir / f"{src.stem}.pdf"
    if pdf_path.suffix.lower() != ".pdf" or not pdf_path.exists():
        raise RuntimeError(f"Unsupported or missing render source: {src}")
    img_dir = work / f"{tag}_png"
    img_dir.mkdir(parents=True, exist_ok=True)
    pdftoppm = shutil.which("pdftoppm")
    if pdftoppm:
        prefix = img_dir / "page"
        subprocess.run([pdftoppm, "-png", "-r", "150", str(pdf_path), str(prefix)], check=True, capture_output=True)
        pages = sorted(img_dir.glob("page-*.png"), key=lambda p: int(p.stem.split("-")[-1]))
        if pages:
            return pages
        raise RuntimeError(f"pdftoppm produced 0 rasterized pages for {pdf_path}")
    sips = shutil.which("sips")
    if not sips:
        raise RuntimeError("Neither 'pdftoppm' (poppler-utils) nor macOS 'sips' is installed for PDF rasterization")
    out_png = img_dir / "page-1.png"
    subprocess.run([sips, "-s", "format", "png", str(pdf_path), "--out", str(out_png)], check=True, capture_output=True)
    if not out_png.exists():
        raise RuntimeError(f"sips produced 0 rasterized pages for {pdf_path}")
    return [out_png]


def decode_png_rgb_over_white(path: Path) -> tuple[int, int, bytes]:
    raw = path.read_bytes()
    if raw[:8] != b"\x89PNG\r\n\x1a\n":
        sips = shutil.which("sips")
        if not sips:
            raise RuntimeError(f"Non-PNG image requires macOS 'sips' conversion: {path}")
        with tempfile.NamedTemporaryFile(suffix=".png", delete=False) as tf:
            tmp_png = Path(tf.name)
        try:
            subprocess.run([sips, "-s", "format", "png", str(path), "--out", str(tmp_png)], check=True, capture_output=True)
            raw = tmp_png.read_bytes()
        finally:
            tmp_png.unlink(missing_ok=True)
    pos = 8
    w = h = bit_depth = color_type = 0
    palette = b""
    idat = bytearray()
    while pos + 8 <= len(raw):
        ln, ctype = struct.unpack(">I4s", raw[pos : pos + 8])
        chunk = raw[pos + 8 : pos + 8 + ln]
        pos += 12 + ln
        if ctype == b"IHDR":
            w, h, bit_depth, color_type, _, _, _ = struct.unpack(">IIBBBBB", chunk)
        elif ctype == b"PLTE":
            palette = chunk
        elif ctype == b"IDAT":
            idat.extend(chunk)
        elif ctype == b"IEND":
            break
    if bit_depth != 8 or color_type not in (0, 2, 3, 4, 6):
        sips = shutil.which("sips")
        if not sips:
            raise RuntimeError(f"Unsupported PNG bit_depth={bit_depth} color_type={color_type} without macOS 'sips': {path}")
        with tempfile.NamedTemporaryFile(suffix=".png", delete=False) as tf:
            tmp_png = Path(tf.name)
        try:
            subprocess.run([sips, "-s", "format", "png", "--setProperty", "bitsPerSample", "8", str(path), "--out", str(tmp_png)], check=True, capture_output=True)
            return decode_png_rgb_over_white(tmp_png)
        finally:
            tmp_png.unlink(missing_ok=True)
    bpp = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}[color_type]
    stride = w * bpp
    stream = zlib.decompress(bytes(idat))
    prev = bytearray(stride)
    cur = bytearray(stride)
    rgb = bytearray(w * h * 3)
    cursor = 0
    out_idx = 0
    for _ in range(h):
        flt = stream[cursor]
        cursor += 1
        row_raw = stream[cursor : cursor + stride]
        cursor += stride
        for i in range(stride):
            a = cur[i - bpp] if i >= bpp else 0
            b = prev[i]
            c = prev[i - bpp] if i >= bpp else 0
            x = row_raw[i]
            if flt == 0:
                cur[i] = x
            elif flt == 1:
                cur[i] = (x + a) & 0xFF
            elif flt == 2:
                cur[i] = (x + b) & 0xFF
            elif flt == 3:
                cur[i] = (x + ((a + b) >> 1)) & 0xFF
            else:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                cur[i] = (x + pr) & 0xFF
        prev[:] = cur
        if color_type == 2:
            rgb[out_idx : out_idx + w * 3] = cur
            out_idx += w * 3
        elif color_type == 6:
            for px in range(w):
                r, g, b, al = cur[px * 4], cur[px * 4 + 1], cur[px * 4 + 2], cur[px * 4 + 3]
                inv = 255 - al
                rgb[out_idx] = (r * al + 255 * inv + 127) // 255
                rgb[out_idx + 1] = (g * al + 255 * inv + 127) // 255
                rgb[out_idx + 2] = (b * al + 255 * inv + 127) // 255
                out_idx += 3
        elif color_type == 0:
            for px in range(w):
                v = cur[px]
                rgb[out_idx] = rgb[out_idx + 1] = rgb[out_idx + 2] = v
                out_idx += 3
        elif color_type == 4:
            for px in range(w):
                g, al = cur[px * 2], cur[px * 2 + 1]
                v = (g * al + 255 * (255 - al) + 127) // 255
                rgb[out_idx] = rgb[out_idx + 1] = rgb[out_idx + 2] = v
                out_idx += 3
        elif color_type == 3:
            for px in range(w):
                idx3 = cur[px] * 3
                rgb[out_idx : out_idx + 3] = palette[idx3 : idx3 + 3]
                out_idx += 3
    return w, h, bytes(rgb)


def resize_rgb_nn(w: int, h: int, rgb: bytes, tw: int, th: int) -> bytes:
    if w == tw and h == th:
        return rgb
    out = bytearray(tw * th * 3)
    for ty in range(th):
        sy = min(h - 1, (ty * h) // th)
        for tx in range(tw):
            sx = min(w - 1, (tx * w) // tw)
            src = (sy * w + sx) * 3
            dst = (ty * tw + tx) * 3
            out[dst : dst + 3] = rgb[src : src + 3]
    return bytes(out)


def to_luma(w: int, h: int, rgb: bytes) -> bytes:
    out = bytearray(w * h)
    for i in range(w * h):
        b = i * 3
        out[i] = (77 * rgb[b] + 150 * rgb[b + 1] + 29 * rgb[b + 2]) >> 8
    return bytes(out)


def ink_coverage(w: int, h: int, rgb: bytes) -> float:
    luma = to_luma(w, h, rgb)
    ink = sum(1 for v in luma if v < 245)
    return ink / float(max(1, w * h))


def normalized_rmse(w: int, h: int, a: bytes, b: bytes) -> float:
    n = len(a)
    mse = sum(((a[i] - b[i]) / 255.0) ** 2 for i in range(n)) / float(max(1, n))
    return math.sqrt(mse)


def block_ssim(w: int, h: int, a: bytes, b: bytes) -> float:
    tw = min(512, max(8, (w // 8) * 8))
    th = max(8, int(round(h * (tw / max(1, w)) / 8.0)) * 8)
    ga = to_luma(tw, th, resize_rgb_nn(w, h, a, tw, th))
    gb = to_luma(tw, th, resize_rgb_nn(w, h, b, tw, th))
    c1, c2 = (0.01 * 255) ** 2, (0.03 * 255) ** 2
    total, blocks = 0.0, 0
    for by in range(0, th, 8):
        for bx in range(0, tw, 8):
            sx = sy = sxx = syy = sxy = 0.0
            for r in range(8):
                base = (by + r) * tw + bx
                for col in range(8):
                    x, y = ga[base + col], gb[base + col]
                    sx += x; sy += y; sxx += x * x; syy += y * y; sxy += x * y
            mx, my = sx / 64.0, sy / 64.0
            vx = max(0.0, sxx / 64.0 - mx * mx)
            vy = max(0.0, syy / 64.0 - my * my)
            vxy = sxy / 64.0 - mx * my
            total += ((2 * mx * my + c1) * (2 * vxy + c2)) / ((mx * mx + my * my + c1) * (vx + vy + c2))
            blocks += 1
    return total / max(1, blocks)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--candidate", required=True)
    ap.add_argument("--reference", required=True)
    ap.add_argument("--max-rmse", type=float, default=0.18)
    ap.add_argument("--json", action="store_true")
    args = ap.parse_args()
    with tempfile.TemporaryDirectory() as td:
        work = Path(td)
        try:
            c_pages = rasterize(Path(args.candidate), work, "cand")
            r_pages = rasterize(Path(args.reference), work, "ref")
        except Exception as exc:
            err = {"passed": False, "error": str(exc)}
            print(json.dumps(err, indent=2) if args.json else f"passed=False error={exc}", file=sys.stderr if not args.json else sys.stdout)
            return 1
        n = min(len(c_pages), len(r_pages))
        if n == 0:
            err = {"passed": False, "pages_candidate": len(c_pages), "pages_reference": len(r_pages), "error": "0 rasterized pages"}
            print(json.dumps(err, indent=2) if args.json else "passed=False error=0 rasterized pages", file=sys.stderr if not args.json else sys.stdout)
            return 1
        rmses, ssims, c_inks, r_inks, blank_fail = [], [], [], [], False
        for i in range(n):
            rw, rh, r_rgb = decode_png_rgb_over_white(r_pages[i])
            cw, ch, c_rgb = decode_png_rgb_over_white(c_pages[i])
            if (cw, ch) != (rw, rh):
                c_rgb = resize_rgb_nn(cw, ch, c_rgb, rw, rh)
                cw, ch = rw, rh
            ci = ink_coverage(cw, ch, c_rgb)
            ri = ink_coverage(rw, rh, r_rgb)
            if ri >= 0.001 and ci < 0.0005:
                blank_fail = True
            c_inks.append(ci)
            r_inks.append(ri)
            rmses.append(normalized_rmse(cw, ch, c_rgb, r_rgb))
            ssims.append(block_ssim(cw, ch, c_rgb, r_rgb))
        max_r, min_s = max(rmses), min(ssims)
        page_match = (len(c_pages) == len(r_pages)) or (Path(args.candidate).suffix.lower() == ".png") or (Path(args.reference).suffix.lower() == ".png")
        ok = (not blank_fail) and page_match and (max_r <= args.max_rmse)
        res = {
            "passed": ok,
            "pages_candidate": len(c_pages),
            "pages_reference": len(r_pages),
            "rmse": round(max_r, 5),
            "max_rmse_threshold": args.max_rmse,
            "ssim": round(min_s, 5),
            "candidate_ink": round(min(c_inks), 5),
            "reference_ink": round(min(r_inks), 5),
        }
        print(
            json.dumps(res, indent=2)
            if args.json
            else f"passed={ok} rmse={res['rmse']} (max={args.max_rmse}) ssim={res['ssim']} ink={res['candidate_ink']}/{res['reference_ink']}"
        )
        return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
