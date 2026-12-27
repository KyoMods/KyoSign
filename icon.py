"""KyoSign app icon generator and bundler.

Commands:
  generate   Render primary + alternate iOS app icon PNGs from Resources/AppIcons/svg/,
             plus AppIcon.png (full-bleed 1024x1024) and docs/app-icon.png + docs/icons-preview.png.
  add <app>  Copy all rendered PNGs from Resources/AppIcons/ into the root of <app>,
             verify every icon referenced by Info.plist exists, and keep the bundle consistent.
"""
import io
import pathlib
import plistlib
import re
import shutil
import subprocess
import sys

here = pathlib.Path(__file__).resolve().parent
icons_dir = here / "Resources" / "AppIcons"
svg_dir = icons_dir / "svg"

# (SVG stem, Info.plist / file prefix, is_primary)
VARIANTS = [
    ("Classic", "AppIcon", True),
    ("OLED", "KyoSignOLED", False),
    ("Sunset", "KyoSignSunset", False),
    ("Spring", "KyoSignSpring", False),
    ("Summer", "KyoSignSummer", False),
    ("Autumn", "KyoSignAutumn", False),
    ("Frost", "KyoSignFrost", False),
    ("Halloween", "KyoSignHalloween", False),
    ("Christmas", "KyoSignChristmas", False),
]

# (filename suffix, pixel dimension)
ICON_SIZES = [
    ("60x60@2x.png", 120),
    ("60x60@3x.png", 180),
    ("76x76@2x~ipad.png", 152),
    ("83.5x83.5@2x~ipad.png", 167),
]


def make_full_bleed(svg: str) -> str:
    """Strip rounded corner radii so iOS receives full-bleed opaque squares."""
    svg = re.sub(r'(<rect\s+width="1240"\s+height="1240"\s+)rx="268"\s*', r"\1", svg)
    svg = re.sub(r'(<clipPath id="tile"><rect\s+width="120"\s+height="120"\s*)rx="26"\s*(/>)', r"\1\2", svg)
    return svg


def render_svg_bytes(svg_bytes: bytes, size: int) -> bytes:
    return subprocess.check_output(
        ["rsvg-convert", "-w", str(size), "-h", str(size)],
        input=svg_bytes,
    )


def generate() -> None:
    from PIL import Image, ImageDraw

    if not shutil.which("rsvg-convert"):
        sys.exit("rsvg-convert is required to run `icon.py generate`.")

    icons_dir.mkdir(parents=True, exist_ok=True)
    # Remove any stale PNGs from previous variant sets.
    for old in icons_dir.glob("*.png"):
        old.unlink()

    preview_images: list[Image.Image] = []

    for stem, prefix, is_primary in VARIANTS:
        svg_path = svg_dir / f"{stem}.svg"
        if not svg_path.is_file():
            sys.exit(f"Missing SVG source: {svg_path}")

        raw_svg = svg_path.read_text(encoding="utf-8")
        full_bleed = make_full_bleed(raw_svg).encode("utf-8")
        png_1024 = render_svg_bytes(full_bleed, 1024)

        rgba = Image.open(io.BytesIO(png_1024)).convert("RGBA")
        rgb = Image.new("RGB", rgba.size, (0, 0, 0))
        rgb.paste(rgba, mask=rgba.getchannel("A"))
        preview_images.append(rgb)

        for suffix, px in ICON_SIZES:
            resized = rgb.resize((px, px), Image.Resampling.LANCZOS)
            out_path = icons_dir / f"{prefix}{suffix}"
            resized.save(out_path, format="PNG", optimize=True)

        if is_primary:
            # Full-bleed 1024x1024 RGB icon for xtool.yml / IPA metadata.
            rgb.save(here / "AppIcon.png", format="PNG", optimize=True)
            # Rounded transparent PNG for GitHub README.
            docs_dir = here / "docs"
            docs_dir.mkdir(parents=True, exist_ok=True)
            readme_png = render_svg_bytes(raw_svg.encode("utf-8"), 512)
            readme_img = Image.open(io.BytesIO(readme_png)).convert("RGBA")
            readme_img.save(docs_dir / "app-icon.png", format="PNG", optimize=True)

    # Render a clean 9-icon horizontal banner for README.md (transparent background).
    tile = 148
    gap = 18
    ss = 4
    cols = len(preview_images)
    banner_w = cols * tile + (cols - 1) * gap
    banner_h = tile
    banner = Image.new("RGBA", (banner_w, banner_h), (0, 0, 0, 0))
    mask = Image.new("L", (tile * ss, tile * ss), 0)
    ImageDraw.Draw(mask).rounded_rectangle(
        (0, 0, tile * ss - 1, tile * ss - 1),
        radius=int(tile * ss * 0.225),
        fill=255,
    )
    mask = mask.resize((tile, tile), Image.Resampling.LANCZOS)
    border = Image.new("RGBA", (tile * ss, tile * ss), (0, 0, 0, 0))
    ImageDraw.Draw(border).rounded_rectangle(
        (ss // 2, ss // 2, tile * ss - 1 - ss // 2, tile * ss - 1 - ss // 2),
        radius=int(tile * ss * 0.225),
        outline=(255, 255, 255, 42),
        width=ss,
    )
    border = border.resize((tile, tile), Image.Resampling.LANCZOS)

    for idx, img in enumerate(preview_images):
        thumb = img.resize((tile, tile), Image.Resampling.LANCZOS)
        x = idx * (tile + gap)
        banner.paste(thumb, (x, 0), mask)
        banner.alpha_composite(border, (x, 0))

    banner.save(here / "docs" / "icons-preview.png", format="PNG", optimize=True)
    print(f"Generated {len(VARIANTS)} icon sets ({len(VARIANTS) * len(ICON_SIZES)} PNGs) in {icons_dir}")


def expected_files_for_info(info: dict) -> list[str]:
    files: list[str] = []
    for key in ("CFBundleIcons", "CFBundleIcons~ipad"):
        bundle = info.get(key) or {}
        is_ipad = key.endswith("~ipad")
        groups = []
        if "CFBundlePrimaryIcon" in bundle:
            groups.append(bundle["CFBundlePrimaryIcon"])
        for alt in (bundle.get("CFBundleAlternateIcons") or {}).values():
            groups.append(alt)
        for group in groups:
            for base in group.get("CFBundleIconFiles") or []:
                if base.endswith("60x60"):
                    files.extend([f"{base}@2x.png", f"{base}@3x.png"])
                elif is_ipad:
                    files.append(f"{base}@2x~ipad.png")
                else:
                    files.append(f"{base}@2x.png")
    return sorted(set(files))


def add(app_path: str) -> None:
    app = pathlib.Path(app_path)
    if not app.is_dir():
        sys.exit(f"App bundle not found: {app}")

    pngs = sorted(icons_dir.glob("*.png"))
    if not pngs:
        sys.exit(f"No rendered icons found in {icons_dir}. Run `python3 icon.py generate`.")

    # Remove stale Assets.car if any previous build created one.
    (app / "Assets.car").unlink(missing_ok=True)
    for png in pngs:
        shutil.copy2(png, app / png.name)

    info_path = app / "Info.plist"
    info = plistlib.loads(info_path.read_bytes())
    missing = [name for name in expected_files_for_info(info) if not (app / name).is_file()]
    if missing:
        sys.exit(f"Missing app icon files referenced by Info.plist: {', '.join(missing)}")


if __name__ == "__main__":
    if sys.argv[1:] == ["generate"]:
        generate()
    elif len(sys.argv) == 3 and sys.argv[1] == "add":
        add(sys.argv[2])
    else:
        sys.exit(__doc__)
