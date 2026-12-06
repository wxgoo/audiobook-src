#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
PDF 页面渲染、图像处理与压缩工具。

用法：
    python minify_pdf.py input.pdf [参数...]

参数说明：
    input_pdf
        必填。待处理的 PDF 文件路径。
    --inspect
        输出最多 5 项嵌入图片信息（编码、DPI、像素尺寸和颜色模式），不生成压缩文件。
    --max-width 像素
        指定每页渲染的目标宽度，按比例缩放。设置后优先使用此宽度；
        未设置时通常按 150 DPI 渲染。若页面是单张全页图像且其分辨率低于
        150 DPI，则使用该图像的较低分辨率，避免放大。宽度必须大于 0。
    --bw
        使用 Otsu 阈值将页面转为黑白二值图。与 --gray 互斥。
    --gray
        将页面转为灰度图。与 --bw 互斥。
    --auto
        根据直方图自动校正页面对比度。
    --dry-run-pages 页数
        仅渲染前 N 个保留页面为 PNG 预览图，然后退出，不生成 PDF。默认 0（关闭）。
    --output-dir 目录
        输出目录，默认为当前目录下的 output。
    --blur 半径
        二值化或灰度转换前应用高斯模糊；默认 0（关闭），不能小于 0。
    --dilate 半径
        模糊或二值化前加粗文字笔画；默认 0（关闭）。支持 0.25 像素步进的小数半径，
        小数半径会先按分母放大处理再缩回（例如 0.5 对应 2 倍放大）。
    --closing
        在模糊或二值化前以 2 倍超采样应用 3x3 闭运算，连接小断笔并填补细小缺口。
    --inpaint
        使用 OpenCV 根据局部闭运算检测并补全文字断口；需要安装 opencv-python。
    --dct-denoise 强度
        对含 DCTDecode（JPEG）图片的页面应用 3x3 中值滤波；1–3 表示滤波次数，
        默认 0（关闭）。即使页面列在 --skip-pages 中仍会应用。
    --skip-pages 页码
        逗号分隔的页码（从 1 开始；支持负数表示从末尾倒数），跳过这些页的
        黑白/灰度/自动对比度/闭运算/inpaint/开运算/膨胀/模糊处理，例如 1,3,-1。页面仍会渲染、
        缩放和重新编码；此参数不跳过 --dct-denoise。
    --drop-pages 页码
        逗号分隔的页码，从输出中完全删除；支持负数页码，例如 2,5,-1。
    --quality 数值
        压缩质量，范围 1–100，默认 75。JPEG 2000 模式映射到 20.2–40 dB
        （75 对应 35 dB）；数值越低文件通常越小、损失越明显。
    --lossless
        使用可逆 JPEG 2000 编码，不新增有损压缩伪影；需要 Pillow 支持 JPEG 2000。
        可能使输出文件变大，此时 --quality 不起作用。
    --max-brightness 数值
        仅在 --gray 下使用。将高于此亮度值的像素设为白色，范围 0–255。

注意：
    ENABLE_OPENING（pdf_image_processor.py）控制是否执行 2 倍超采样开运算，默认关闭；启用可能削弱细小笔画。
    页面图像处理集中在 pdf_image_processor.PdfImageProcessor，可单独用该脚本处理单张图片进行调试。
    对最终为 1-bit 的黑白页，程序会比较无损 JBIG2Decode（若系统装有 jbig2enc）、
    JPXDecode 与 FlateDecode 的图像流大小，自动选用较小者。
    --skip-pages 只跳过页面图像处理，不会保留原始页面数据或原始编码。
    --bw 与 --gray 不能同时使用；--max-brightness 必须与 --gray 同时使用。
"""

import argparse
import io
import math
import re
import shutil
import struct
import subprocess
import tempfile
import zlib
from collections import Counter
from pathlib import Path
from typing import Optional

import fitz
from PIL import Image
from PIL import ImageFilter
from PIL import ImageOps


def _otsu_threshold(gray_img: Image.Image) -> int:
    """Compute Otsu threshold from a grayscale image."""
    hist = gray_img.histogram()
    total = sum(hist)
    if total == 0:
        return 127

    sum_total = 0
    for i, count in enumerate(hist):
        sum_total += i * count

    sum_bg = 0
    weight_bg = 0
    var_max = -1.0
    threshold = 127

    for i, count in enumerate(hist):
        weight_bg += count
        if weight_bg == 0:
            continue

        weight_fg = total - weight_bg
        if weight_fg == 0:
            break

        sum_bg += i * count
        mean_bg = sum_bg / weight_bg
        mean_fg = (sum_total - sum_bg) / weight_fg

        var_between = weight_bg * weight_fg * (mean_bg - mean_fg) ** 2
        if var_between > var_max:
            var_max = var_between
            threshold = i

    return threshold


def _to_binary(img: Image.Image) -> Image.Image:
    """Convert image to black/white with Otsu threshold."""
    gray = img.convert("L")
    threshold = _otsu_threshold(gray)
    return gray.point(lambda x: 255 if x > threshold else 0, mode="1")


def _auto_correct_by_histogram(img: Image.Image) -> Image.Image:
    """Auto-correct image contrast based on page histogram."""
    # Use a small cutoff to avoid extreme outliers dominating the stretch.
    return ImageOps.autocontrast(img, cutoff=1)

def _jbig2_encoder_path() -> Optional[str]:
    """Return the path to the jbig2enc executable when it is available."""
    return shutil.which("jbig2")


def _format_file_size(size_bytes: int) -> str:
    """Format a file size in KB or MB, switching to MB at 1024 KB."""
    size_kb = size_bytes / 1024
    if size_kb >= 1024:
        return f"{size_kb / 1024:.2f} MB"
    return f"{size_kb:.2f} KB"

def _apply_qualify(img: Image.Image, qualify: int) -> Image.Image:
    """Apply quality factor by JPEG re-encode for each page image."""
    if img.mode == "1":
        return img

    work_img = img if img.mode in ("RGB", "L") else img.convert("RGB")
    buffer = io.BytesIO()
    work_img.save(buffer, format="JPEG", quality=qualify, optimize=True)
    buffer.seek(0)
    jpeg_img = Image.open(buffer)
    result = jpeg_img.copy()
    jpeg_img.close()
    return result


def _apply_dilation(img: Image.Image, dilate: int) -> Image.Image:
    """Apply dilation to thicken text strokes before blur or binarization."""
    if dilate <= 0:
        return img

    size = dilate * 2 + 1
    if size < 3:
        size = 3
    if size % 2 == 0:
        size += 1

    return img.filter(ImageFilter.MaxFilter(size=size))


def _parse_page_selection(page_spec: str, total_pages: int, option_name: str) -> set[int]:
    """Parse comma-separated page numbers (1-based, supports negative reverse index)."""
    if not page_spec.strip():
        return set()

    parsed: set[int] = set()
    tokens = [item.strip() for item in page_spec.split(",") if item.strip()]
    for token in tokens:
        try:
            number = int(token)
        except ValueError as exc:
            raise ValueError(f"Invalid page number in {option_name}: {token}") from exc

        if number == 0:
            raise ValueError(f"Page number 0 is invalid in {option_name}")

        if number > 0:
            index = number - 1
        else:
            index = total_pages + number

        if index < 0 or index >= total_pages:
            raise ValueError(f"Page number out of range in {option_name}: {token}")

        parsed.add(index)

    return parsed


def _page_options(args: argparse.Namespace, page: fitz.Page, skip_filters: bool) -> ImageProcessOptions:
    """Build the image processing options for one page."""
    to_bw = (args.bw or _is_bilevel_page(page)) and not skip_filters
    to_gray = args.gray and not skip_filters and not to_bw
    return ImageProcessOptions(
        to_bw=to_bw,
        to_gray=to_gray,
        auto_correct=args.auto and not skip_filters,
        max_brightness=args.max_brightness if to_gray else None,
        dilate=args.dilate if not skip_filters else 0.0,
        blur=args.blur if not skip_filters else 0.0,
        closing=args.closing and not skip_filters,
        opening=ENABLE_OPENING and not skip_filters,
        inpaint=args.inpaint and not skip_filters,
        dct_denoise=args.dct_denoise,
    )


def _render_page(page: fitz.Page, options: ImageProcessOptions, max_width: Optional[int]) -> Image.Image:
    src_width = float(page.rect.width)
    if max_width and src_width > 0:
        scale = max_width / src_width
    else:
        scale = 1.0
    scale = max(scale, 0.01)

    matrix = fitz.Matrix(scale, scale)
    pix = page.get_pixmap(matrix=matrix, alpha=False)
    mode = "RGB" if pix.n >= 3 else "L"
    img = Image.frombytes(mode, (pix.width, pix.height), pix.samples)

    if auto_correct:
        img = _auto_correct_by_histogram(img)

    if dilate and dilate > 0:
        img = _apply_dilation(img, dilate)

    if blur and blur > 0:
        img = img.filter(ImageFilter.GaussianBlur(radius=blur))

    if to_bw:
        img = _to_binary(img)
    elif to_gray:
        img = img.convert("L")
        if max_brightness is not None:
            img = _cleanup_gray_background(img, max_brightness)
    elif mode != "RGB":
        img = img.convert("RGB")

    return img


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Minify PDF by scaling and optional binarization.")
    parser.add_argument("input_pdf", help="Input PDF path")
    parser.add_argument(
        "--inspect",
        action="store_true",
        help="Show up to 5 distinct embedded image encodings and resolutions, then exit.",
    )
    parser.add_argument(
        "--max-width",
        type=int,
        default=None,
        help="Target max page width in pixels. Each page is scaled proportionally.",
    )
    mode_group = parser.add_mutually_exclusive_group()
    mode_group.add_argument(
        "--bw",
        action="store_true",
        help="Convert color pages into black/white binary pages using Otsu threshold.",
    )
    mode_group.add_argument(
        "--gray",
        action="store_true",
        help="Convert pages to grayscale. Cannot be used with --bw.",
    )
    parser.add_argument(
        "--auto",
        action="store_true",
        help="Auto-correct each page using histogram-based contrast adjustment.",
    )
    parser.add_argument(
        "--dry-run-pages",
        type=int,
        default=0,
        help="Process first N pages only, export as images, then exit.",
    )
    parser.add_argument(
        "--output-dir",
        default="output",
        help="Output directory. Defaults to ./output",
    )
    parser.add_argument(
        "--blur",
        type=float,
        default=0.0,
        help="Gaussian blur radius applied to each page image before binarization/grayscale. Useful for smoothing stroke gaps.",
    )
    parser.add_argument(
        "--dilate",
        type=float,
        default=0,
        help="Dilation radius in pixels; supports 0.25-pixel increments with up to 4x supersampling.",
    )
    parser.add_argument(
        "--closing",
        action="store_true",
        help="Apply a supersampled 3x3 morphological closing before blur or binarization.",
    )
    parser.add_argument(
        "--inpaint",
        action="store_true",
        help="Use OpenCV to repair small gaps in dark text strokes. Requires opencv-python.",
    )
    parser.add_argument(
        "--dct-denoise",
        type=int,
        default=0,
        help="DCTDecode pages only: apply 1-3 passes of a 3x3 median filter. 0 disables it; also applies to --skip-pages.",
    )
    parser.add_argument(
        "--skip-pages",
        default="",
        help="Comma-separated pages to skip bw/gray/auto/closing/inpaint/opening/dilation/blur (supports negative, e.g. 1,3,-1).",
    )
    parser.add_argument(
        "--drop-pages",
        default="",
        help="Comma-separated pages to drop from output entirely (supports negative, e.g. 2,5,-1).",
    )
    parser.add_argument(
        "--quality",
        type=int,
        default=75,
        help="Per-page quality factor (1-100). Lower means smaller file with more loss.",
    )
    parser.add_argument(
        "--lossless",
        action="store_true",
        help="Use reversible JPEG 2000 encoding to avoid adding compression artifacts. Requires JPEG 2000 support.",
    )
    parser.add_argument(
        "--max-brightness",
        type=int,
        default=None,
        help="In --gray mode, pixels above this brightness (0-255) are set to white.",
    )
    # 让 --skip-pages -1,-2 这类逗号分隔的负数页码被识别为取值而非选项。
    parser._negative_number_matcher = re.compile(r"^-\d+(,\s*-?\d+)*$")
    return parser.parse_args()


def main() -> int:
    args = parse_args()

    input_path = Path(args.input_pdf).expanduser().resolve()
    if not input_path.exists():
        raise FileNotFoundError(f"Input PDF not found: {input_path}")
    if input_path.suffix.lower() != ".pdf":
        raise ValueError(f"Input file must be a PDF: {input_path}")
    print(f"Source file size: {input_path.stat().st_size / 1024:.2f} KB")
    jbig2_encoder = _jbig2_encoder_path()
    if jbig2_encoder:
        print(f"JBIG2Enc: available ({jbig2_encoder})")
    else:
        print("JBIG2Enc: not available")
    if args.max_width is not None and args.max_width <= 0:
        raise ValueError("--max-width must be a positive integer")
    if args.dry_run_pages < 0:
        raise ValueError("--dry-run-pages must be >= 0")
    if args.quality < 1 or args.quality > 100:
        raise ValueError("--quality must be in range 1-100")
    ImageProcessOptions(
        to_gray=args.gray,
        max_brightness=args.max_brightness,
        dilate=args.dilate,
        blur=args.blur,
        dct_denoise=args.dct_denoise,
        inpaint=args.inpaint,
    )

    doc = fitz.open(str(input_path))
    total_pages = len(doc)
    if total_pages == 0:
        raise ValueError("Input PDF has no pages")
    if args.inspect:
        _print_distinct_image_info(doc)
        doc.close()
        return 0

    use_jpeg2000 = features.check_codec("jpg_2000")
    if args.lossless and not use_jpeg2000:
        raise ValueError("--lossless requires Pillow JPEG 2000 support")

    output_dir = Path(args.output_dir).expanduser().resolve()
    output_dir.mkdir(parents=True, exist_ok=True)
    output_pdf = output_dir / f"{input_path.stem}_minify.pdf"
    if use_jpeg2000:
        print("JPEG 2000 support: available.")
    else:
        print("Warning: Pillow JPEG 2000 support is unavailable; using JPEG compression.")

    skip_page_indices = _parse_page_selection(args.skip_pages, total_pages, "--skip-pages")
    drop_page_indices = _parse_page_selection(args.drop_pages, total_pages, "--drop-pages")
    kept_page_indices = [index for index in range(total_pages) if index not in drop_page_indices]
    if not kept_page_indices:
        raise ValueError("All pages were dropped by --drop-pages")

    dry_run_pages = min(args.dry_run_pages, len(kept_page_indices))
    if dry_run_pages > 0:
        for output_index, page_index in enumerate(kept_page_indices[:dry_run_pages], start=1):
            page = doc.load_page(page_index)
            skip_filters = page_index in skip_page_indices
            img = _render_page(
                page,
                args.max_width,
                args.bw and not skip_filters,
                args.gray and not skip_filters,
                args.auto and not skip_filters,
                args.max_brightness if args.gray and not skip_filters else None,
                args.dilate if not skip_filters else 0,
                args.blur if not skip_filters else 0.0,
            )
            preview_path = output_dir / f"{input_path.stem}_preview_{output_index:04d}.png"
            img.save(preview_path, format="PNG")
            print(f"[dry-run] saved: {preview_path}")
        doc.close()
        print(f"Dry run completed: {dry_run_pages} page(s)")
        return 0

    images = []
    for page_index in kept_page_indices:
        page = doc.load_page(page_index)
        skip_filters = page_index in skip_page_indices
        img = _render_page(
            page,
            args.max_width,
            args.bw and not skip_filters,
            args.gray and not skip_filters,
            args.auto and not skip_filters,
            args.max_brightness if args.gray and not skip_filters else None,
            args.dilate if not skip_filters else 0.0,
            args.blur if not skip_filters else 0.0,
        )
        # PDF encoder expects RGB/L/1 with consistent dimensions per page.
        if img.mode not in ("RGB", "L", "1"):
            img = img.convert("RGB")
        img = _apply_qualify(img, args.qualify)
        images.append(img)
        page_sizes.append((page.rect.width, page.rect.height))

    _print_distinct_image_info(doc)
    doc.close()

    first, *rest = images
    first.save(
        output_pdf,
        save_all=True,
        append_images=rest,
        optimize=True,
        resolution=150,
    )

    # Ensure creator metadata is written in the final PDF.
    meta_doc = fitz.open(str(output_pdf))
    metadata = meta_doc.metadata or {}
    metadata["creator"] = "MyBooks(https://mybooks.top)"
    metadata["title"] = input_path.stem
    meta_doc.set_metadata(metadata)
    meta_doc.save(str(output_pdf), incremental=True, encryption=fitz.PDF_ENCRYPT_KEEP)
    meta_doc.close()

    print(f"Saved minified PDF: {output_pdf}")
    print(f"Output file size: {_format_file_size(output_pdf.stat().st_size)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
