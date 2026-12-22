#!/usr/bin/env python3
"""Build the mid/low texture LOD copies used by bundle.gd.

Only the oversized 4096x4096 sheets get copies:
  data/tex_lod2/<name>  half size   (mid quality, divisor 2)
  data/tex_lod4/<name>  quarter size (low quality, divisor 4)
Everything else stays in data/tex and bundle.gd falls back to it automatically.
"""
from __future__ import annotations

import sys
from pathlib import Path

try:
    from PIL import Image
except ImportError:
    print("Pillow is required: pip install pillow", file=sys.stderr)
    raise

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "data" / "tex"
DST = {2: ROOT / "data" / "tex_lod2", 4: ROOT / "data" / "tex_lod4"}
MAX_DIM = 2048  # only sheets larger than this need LOD copies


def main() -> int:
    if not SRC.is_dir():
        print(f"missing {SRC}", file=sys.stderr)
        return 1
    for d in DST.values():
        d.mkdir(parents=True, exist_ok=True)
    built = []
    for src in sorted(SRC.glob("*.png")):
        with Image.open(src) as img:
            w, h = img.size
            if max(w, h) <= MAX_DIM:
                continue
            for div, out_dir in DST.items():
                size = (max(1, round(w / div)), max(1, round(h / div)))
                out = img.resize(size, Image.Resampling.LANCZOS)
                # Preserve alpha exactly when the source has it; keep the source mode otherwise.
                out.save(out_dir / src.name, optimize=True)
                built.append((src.name, div, size))
    for name, div, size in built:
        print(f"{name}  /{div}  ->  {size[0]}x{size[1]}")
    if not built:
        print("no oversized textures found")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
