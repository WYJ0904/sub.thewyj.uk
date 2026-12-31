"""
Generate pixel-faithful Meridian M3 brand icons for Windows and Android
directly from the committed official SVG (`assets/branding/meridian-logo.svg`,
commit 77f0aca276d41df29d8c0df598de19f558b5fa7f in WYJ0904/sub.thewyj.uk).

No redesign, no color change, no proportion change.
Renders via Microsoft Edge headless (exact Chromium SVG rasterizer) and packs
Windows multi-resolution PNG-in-ICO files directly in pure Python.
"""
from __future__ import annotations

import os
import shutil
import struct
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SVG_PATH = ROOT / "assets" / "branding" / "meridian-logo.svg"
WIN_RES = ROOT / "windows" / "runner" / "resources"
ANDROID_RES = ROOT / "android" / "app" / "src" / "main" / "res"
EDGE = Path(os.environ.get("CHROMIUM_PATH", "chrome.exe"))

# Exact verbatim SVG from WYJ0904/sub.thewyj.uk@77f0aca2
OFFICIAL_SVG = SVG_PATH.read_text(encoding="utf-8").strip()

# Exact geometry extracted verbatim for Android VectorDrawable & tray status dots
M3_PATH_1 = "M22.8 73.5 A42.3 42.3 0 0 1 99.8 41.5"
M3_PATH_2 = "M106.3 73.0 A42.8 42.8 0 0 1 27 86 C48 86 57 82 70 66 S94 54 105 54"
M3_BG = "#DCE7EF"
M3_FG = "#102C4B"


def render_svg_png(svg_markup: str, size: int, out_png: Path, tmp_dir: Path, transparent: bool = True) -> None:
    html_file = tmp_dir / f"render_{size}_{out_png.stem}.html"
    bg_css = "transparent" if transparent else "#FFFFFF"
    html = f"""<!doctype html>
<html>
<head><meta charset="utf-8"><style>
* {{ margin: 0; padding: 0; box-sizing: border-box; }}
html, body {{ width: {size}px; height: {size}px; overflow: hidden; background: {bg_css}; }}
svg {{ width: {size}px; height: {size}px; display: block; }}
</style></head>
<body>{svg_markup}</body>
</html>"""
    html_file.write_text(html, encoding="utf-8")
    url = html_file.as_uri()
    out_png.parent.mkdir(parents=True, exist_ok=True)
    user_data = tmp_dir / "edge_profile"
    user_data.mkdir(parents=True, exist_ok=True)
    cmd = [
        str(EDGE),
        "--disable-gpu",
        "--no-sandbox",
        "--hide-scrollbars",
        f"--user-data-dir={user_data}",
        "--force-device-scale-factor=1",
        f"--window-size={size},{size}",
        "--default-background-color=00000000",
        f"--screenshot={out_png}",
        url,
    ]
    res = subprocess.run(cmd, capture_output=True, text=True, timeout=30)
    if not out_png.exists() or out_png.stat().st_size == 0:
        raise RuntimeError(f"Edge render failed for {out_png}: rc={res.returncode} stdout={res.stdout} err={res.stderr}")


def pack_ico(png_entries: list[tuple[int, bytes]], out_ico: Path) -> None:
    """Pack PNG images directly into a valid Windows Vista+ multi-res ICO file."""
    out_ico.parent.mkdir(parents=True, exist_ok=True)
    count = len(png_entries)
    header = struct.pack("<HHH", 0, 1, count)
    dir_entries = []
    offset = 6 + 16 * count
    blobs = []
    for size, data in png_entries:
        w = 0 if size >= 256 else size
        h = 0 if size >= 256 else size
        entry = struct.pack("<BBBBHHII", w, h, 0, 0, 1, 32, len(data), offset)
        dir_entries.append(entry)
        blobs.append(data)
        offset += len(data)
    out_ico.write_bytes(header + b"".join(dir_entries) + b"".join(blobs))


def with_status_dot(svg_base: str, dot_color: str) -> str:
    """Keep M3 logo 100% unchanged and add a minimal corner status dot for tray icons only."""
    dot = f'<circle cx="106" cy="106" r="17" fill="#FFFFFF"/><circle cx="106" cy="106" r="12.5" fill="{dot_color}"/>'
    return svg_base.replace("</svg>", dot + "</svg>")


def with_circle_mask(svg_base: str) -> str:
    """Circular mask wrapper strictly for Android legacy ic_launcher_round PNGs."""
    inner = svg_base.replace('rx="29"', 'rx="64"')
    return inner


def write_android_vectors() -> None:
    # 1. Background color
    (ANDROID_RES / "values" / "ic_launcher_background.xml").write_text(
        f"""<?xml version="1.0" encoding="utf-8"?>
<resources>
    <color name="ic_launcher_background">{M3_BG}</color>
</resources>
""",
        encoding="utf-8",
    )

    # 2. Adaptive icon foreground (scaled to Android 66/108 safe zone without changing M3 proportions!)
    # M3 content sits in [22..106] inside 128x128; mapping 128->72 centered inside 108 (offset 18,18, scale 0.5625)
    # keeps full orbit and node comfortably inside the adaptive mask on Samsung One UI, Pixel, etc.
    fg_xml = f"""<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="128"
    android:viewportHeight="128">
    <group
        android:translateX="19.2"
        android:translateY="19.2"
        android:scaleX="0.7"
        android:scaleY="0.7">
        <path
            android:pathData="{M3_PATH_1}"
            android:strokeColor="{M3_FG}"
            android:strokeWidth="7.5"
            android:strokeLineCap="round"
            android:strokeLineJoin="round" />
        <path
            android:pathData="{M3_PATH_2}"
            android:strokeColor="{M3_FG}"
            android:strokeWidth="7.5"
            android:strokeLineCap="round"
            android:strokeLineJoin="round" />
        <path
            android:pathData="M105,54 m-9.1,0 a9.1,9.1 0 1,0 18.2,0 a9.1,9.1 0 1,0 -18.2,0"
            android:fillColor="{M3_FG}" />
    </group>
</vector>
"""
    (ANDROID_RES / "drawable" / "ic_launcher_foreground.xml").write_text(fg_xml, encoding="utf-8")

    # 3. Monochrome themed icon (Android 13+ / Samsung One UI Material You)
    mono_xml = f"""<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="128"
    android:viewportHeight="128">
    <group
        android:translateX="19.2"
        android:translateY="19.2"
        android:scaleX="0.7"
        android:scaleY="0.7">
        <path
            android:pathData="{M3_PATH_1}"
            android:strokeColor="#000000"
            android:strokeWidth="7.5"
            android:strokeLineCap="round"
            android:strokeLineJoin="round" />
        <path
            android:pathData="{M3_PATH_2}"
            android:strokeColor="#000000"
            android:strokeWidth="7.5"
            android:strokeLineCap="round"
            android:strokeLineJoin="round" />
        <path
            android:pathData="M105,54 m-9.1,0 a9.1,9.1 0 1,0 18.2,0 a9.1,9.1 0 1,0 -18.2,0"
            android:fillColor="#000000" />
    </group>
</vector>
"""
    (ANDROID_RES / "drawable" / "ic_launcher_monochrome.xml").write_text(mono_xml, encoding="utf-8")

    # 4. Adaptive launcher icon XMLs (with monochrome!)
    anydpi = ANDROID_RES / "mipmap-anydpi-v26"
    anydpi.mkdir(parents=True, exist_ok=True)
    adaptive = """<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@color/ic_launcher_background" />
    <foreground android:drawable="@drawable/ic_launcher_foreground" />
    <monochrome android:drawable="@drawable/ic_launcher_monochrome" />
</adaptive-icon>
"""
    (anydpi / "ic_launcher.xml").write_text(adaptive, encoding="utf-8")
    (anydpi / "ic_launcher_round.xml").write_text(adaptive, encoding="utf-8")

    # 5. VPN Notification bar & Quick Settings tile monochrome white icons (24dp)
    stat_xml = f"""<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="24dp"
    android:height="24dp"
    android:viewportWidth="128"
    android:viewportHeight="128">
    <group
        android:translateX="-6"
        android:translateY="-6"
        android:scaleX="1.09375"
        android:scaleY="1.09375">
        <path
            android:pathData="{M3_PATH_1}"
            android:strokeColor="#FFFFFF"
            android:strokeWidth="9.0"
            android:strokeLineCap="round"
            android:strokeLineJoin="round" />
        <path
            android:pathData="{M3_PATH_2}"
            android:strokeColor="#FFFFFF"
            android:strokeWidth="9.0"
            android:strokeLineCap="round"
            android:strokeLineJoin="round" />
        <path
            android:pathData="M105,54 m-10.5,0 a10.5,10.5 0 1,0 21,0 a10.5,10.5 0 1,0 -21,0"
            android:fillColor="#FFFFFF" />
    </group>
</vector>
"""
    (ANDROID_RES / "drawable" / "ic_stat_meridian.xml").write_text(stat_xml, encoding="utf-8")
    (ANDROID_RES / "drawable" / "ic_tile_meridian.xml").write_text(stat_xml, encoding="utf-8")

    # 6. Android Splash / Launch Screen (light & dark compatible background with exact M3 logo)
    (ANDROID_RES / "values" / "colors.xml").write_text(
        """<?xml version="1.0" encoding="utf-8"?>
<resources>
    <color name="launch_bg">#F4F5F7</color>
</resources>
""",
        encoding="utf-8",
    )
    (ANDROID_RES / "values-night" / "colors.xml").write_text(
        """<?xml version="1.0" encoding="utf-8"?>
<resources>
    <color name="launch_bg">#0B0D10</color>
</resources>
""",
        encoding="utf-8",
    )
    launch_xml = """<?xml version="1.0" encoding="utf-8"?>
<layer-list xmlns:android="http://schemas.android.com/apk/res/android">
    <item android:drawable="@color/launch_bg" />
    <item
        android:width="96dp"
        android:height="96dp"
        android:gravity="center"
        android:drawable="@drawable/ic_splash_meridian" />
</layer-list>
"""
    (ANDROID_RES / "drawable" / "launch_background.xml").write_text(launch_xml, encoding="utf-8")
    (ANDROID_RES / "drawable-v21" / "launch_background.xml").write_text(launch_xml, encoding="utf-8")
    splash_vec = f"""<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="128dp"
    android:height="128dp"
    android:viewportWidth="128"
    android:viewportHeight="128">
    <path
        android:pathData="M29,0 L99,0 A29,29 0 0,1 128,29 L128,99 A29,29 0 0,1 99,128 L29,128 A29,29 0 0,1 0,99 L0,29 A29,29 0 0,1 29,0 Z"
        android:fillColor="{M3_BG}" />
    <path
        android:pathData="{M3_PATH_1}"
        android:strokeColor="{M3_FG}"
        android:strokeWidth="7.5"
        android:strokeLineCap="round"
        android:strokeLineJoin="round" />
    <path
        android:pathData="{M3_PATH_2}"
        android:strokeColor="{M3_FG}"
        android:strokeWidth="7.5"
        android:strokeLineCap="round"
        android:strokeLineJoin="round" />
    <path
        android:pathData="M105,54 m-9.1,0 a9.1,9.1 0 1,0 18.2,0 a9.1,9.1 0 1,0 -18.2,0"
        android:fillColor="{M3_FG}" />
</vector>
"""
    (ANDROID_RES / "drawable" / "ic_splash_meridian.xml").write_text(splash_vec, encoding="utf-8")


def main() -> None:
    if not EDGE.exists():
        raise FileNotFoundError(f"Edge not found at {EDGE}")
    tmp = Path(tempfile.mkdtemp(prefix="meridian_icons_"))
    try:
        # Windows app_icon.ico (pure unmodified M3 logo)
        win_sizes = [16, 24, 32, 48, 64, 128, 256]
        app_entries = []
        for s in win_sizes:
            png = tmp / f"app_{s}.png"
            render_svg_png(OFFICIAL_SVG, s, png, tmp)
            app_entries.append((s, png.read_bytes()))
        pack_ico(app_entries, WIN_RES / "app_icon.ico")
        print(f"Wrote {WIN_RES / 'app_icon.ico'}")

        # Windows preview PNG for README / branding verification
        preview_out = ROOT / "assets" / "branding" / "meridian-m3-256.png"
        render_svg_png(OFFICIAL_SVG, 256, preview_out, tmp)
        print(f"Wrote {preview_out}")

        # Windows tray status icons (base M3 untouched + subtle corner status dot)
        tray_states = {
            "tray_idle.ico": "#7E8694",
            "tray_connected.ico": "#157A4B",
            "tray_sysproxy.ico": "#0F5CD6",
            "tray_tun.ico": "#6D28D9",
        }
        tray_sizes = [16, 24, 32, 48]
        for fname, color in tray_states.items():
            svg = with_status_dot(OFFICIAL_SVG, color)
            entries = []
            for s in tray_sizes:
                png = tmp / f"{Path(fname).stem}_{s}.png"
                render_svg_png(svg, s, png, tmp)
                entries.append((s, png.read_bytes()))
            pack_ico(entries, WIN_RES / fname)
            print(f"Wrote {WIN_RES / fname}")

        # Android legacy mipmap PNGs (square rounded + round)
        android_densities = {
            "mipmap-mdpi": 48,
            "mipmap-hdpi": 72,
            "mipmap-xhdpi": 96,
            "mipmap-xxhdpi": 144,
            "mipmap-xxxhdpi": 192,
        }
        round_svg = with_circle_mask(OFFICIAL_SVG)
        for folder, s in android_densities.items():
            render_svg_png(OFFICIAL_SVG, s, ANDROID_RES / folder / "ic_launcher.png", tmp)
            render_svg_png(round_svg, s, ANDROID_RES / folder / "ic_launcher_round.png", tmp)
            print(f"Wrote Android {folder} ({s}x{s})")

        # Android adaptive, monochrome, notification, QS tile & splash vectors
        write_android_vectors()
        print("Wrote Android vector drawables, adaptive icon XMLs, and splash screen.")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    main()
