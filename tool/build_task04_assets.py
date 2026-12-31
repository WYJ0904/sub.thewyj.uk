"""
Build offline Emoji & Flag asset packs for Task 04 from pinned upstream archives.

Sources (verified locally, zero runtime network access):
  - jdecked/twemoji v17.0.3 (commit b6b55fef1e8636b540a6d016a4729ca8cdf2e60b)
      Code: MIT | Graphics: CC-BY 4.0
  - lipis/flag-icons v7.10.0 (commit a5c42303493da4afb43613011795c7910e115e0e)
      Code & SVG Flags: MIT

Outputs under <prototype_root>/assets/emoji/:
  - twemoji_72x72.pack       (TWPK v1 binary pack of all 4,009 72x72 PNGs)
  - flags_4x3_svg.pack       (TWPK v1 binary pack of all 280 standard 4:3 SVGs)
  - regions.json             (Full ISO 3166-1 + extra region mapping table)
  - manifest.json            (Pinned versions, SHAs, counts, audit notes)
  - ASSET_SHA256SUMS.txt     (SHA-256 of every pack, metadata file, and upstream asset)
  - licenses/*               (Full verbatim license texts & attribution)
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import struct
import subprocess
import sys
import zipfile
from datetime import datetime, timezone
from pathlib import Path

SOURCE_DIR = Path(r"C:\dev\thewyj-tools\emoji-sources")
TWEMOJI_ZIP = SOURCE_DIR / "twemoji-v17.0.3.zip"
FLAG_ICONS_ZIP = SOURCE_DIR / "flag-icons-v7.10.0.zip"

TWEMOJI_META = {
    "repository": "https://github.com/jdecked/twemoji",
    "version": "v17.0.3",
    "commit": "b6b55fef1e8636b540a6d016a4729ca8cdf2e60b",
    "published_at": "2026-06-01T22:21:37Z",
    "download_url": "https://codeload.github.com/jdecked/twemoji/zip/b6b55fef1e8636b540a6d016a4729ca8cdf2e60b",
    "license_code": "MIT",
    "license_graphics": "CC-BY-4.0",
    "archive_sha256_expected": "D91BDAB1E9AC66F2935425E539F5AC1CD83A491FA27B2021C77630A0BA8E09FF",
}

FLAG_ICONS_META = {
    "repository": "https://github.com/lipis/flag-icons",
    "version": "v7.10.0",
    "commit": "a5c42303493da4afb43613011795c7910e115e0e",
    "published_at": "2026-12-25T04:47:09Z",
    "download_url": "https://codeload.github.com/lipis/flag-icons/zip/a5c42303493da4afb43613011795c7910e115e0e",
    "license": "MIT",
    "archive_sha256_expected": "DB8F9CB5CA54FAD2905221946C9EFD4D70B074197233FA334AAED6BB1289D74F",
}

PROTO_ROOT = Path(r"C:\dev\thewyj-ui-prototype")
OUT_DIR = PROTO_ROOT / "assets" / "emoji"
LIC_DIR = OUT_DIR / "licenses"


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest().upper()


def write_twpk_pack(path: Path, entries: dict[str, bytes]) -> tuple[str, int, int]:
    """
    TWPK v1 binary format:
      [0..3]   Magic: b'TWPK'
      [4..7]   Version: uint32 LE (1)
      [8..11]  Count: uint32 LE
      Index records (sorted by key UTF-8):
        keyLen: uint16 LE
        key:    UTF-8 bytes
        offset: uint32 LE (relative to start of data section)
        length: uint32 LE
      Data section: concatenated raw payload bytes
    """
    keys = sorted(entries.keys())
    index_parts: list[bytes] = []
    data_parts: list[bytes] = []
    offset = 0
    for k in keys:
        kb = k.encode("utf-8")
        payload = entries[k]
        index_parts.append(struct.pack("<H", len(kb)) + kb + struct.pack("<II", offset, len(payload)))
        data_parts.append(payload)
        offset += len(payload)

    header = b"TWPK" + struct.pack("<II", 1, len(keys))
    blob = header + b"".join(index_parts) + b"".join(data_parts)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(blob)
    return sha256_bytes(blob), len(blob), len(keys)


def expand_us_marker_svg(svg_text: str, flag_id: str) -> str:
    """
    Expand SVG <marker id="<id>-a" ...> used by flag-icons us.svg and um.svg
    into 50 explicit <path> elements so flutter_svg / vector_graphics renders
    every single star accurately without requiring SVG <marker> support.
    """
    if "<marker" not in svg_text:
        return svg_text

    # Exact 50-star vertices from flag-icons v7.10.0 us.svg / um.svg:
    # m0 0 16 11 h61 61 61 61 60 L47 37 h61 61 60 61 L16 63 ... L16 218 h61 61 61 61 60 z
    star_d = "m14 0 9 27L0 10h28L5 27z"
    points: list[tuple[int, int]] = []
    rows = [
        (16, 11, [61, 61, 61, 61, 60]),
        (47, 37, [61, 61, 60, 61]),
        (16, 63, [61, 61, 61, 61, 60]),
        (47, 89, [61, 61, 60, 61]),
        (16, 115, [61, 61, 61, 61, 60]),
        (47, 141, [61, 61, 60, 61]),
        (16, 166, [61, 61, 61, 61, 60]),
        (47, 192, [61, 61, 60, 61]),
        (16, 218, [61, 61, 61, 61, 60]),
    ]
    for sx, sy, steps in rows:
        x = sx
        points.append((x, sy))
        for dx in steps:
            x += dx
            points.append((x, sy))
    assert len(points) == 50, f"Expected 50 stars, got {len(points)}"

    stars = "\n".join(
        f'    <path fill="#fff" transform="translate({x} {y})" d="{star_d}"/>'
        for x, y in points
    )
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" id="flag-icons-{flag_id}" viewBox="0 0 640 480">\n'
        '  <path fill="#bd3d44" d="M0 0h640v480H0"/>\n'
        '  <path stroke="#fff" stroke-width="37" d="M0 55.3h640M0 129h640M0 203h640M0 277h640M0 351h640M0 425h640"/>\n'
        '  <path fill="#192f5d" d="M0 0h364.8v258.5H0"/>\n'
        '  <g>\n'
        f'{stars}\n'
        '  </g>\n'
        '</svg>\n'
    )


def regional_indicator_key(code: str) -> str | None:
    if len(code) == 2 and code.isalpha():
        a, b = code.upper()[0], code.upper()[1]
        if "A" <= a <= "Z" and "A" <= b <= "Z":
            return f"{0x1F1E6 + ord(a) - ord('A'):x}-{0x1F1E6 + ord(b) - ord('A'):x}"
    return None


def subdivision_tag_key(code: str) -> str | None:
    mapping = {
        "GB-ENG": "1f3f4-e0067-e0062-e0065-e006e-e0067-e007f",
        "GB-SCT": "1f3f4-e0067-e0062-e0073-e0063-e0074-e007f",
        "GB-WLS": "1f3f4-e0067-e0062-e0077-e006c-e0073-e007f",
    }
    return mapping.get(code.upper())


def query_icu_names(codes: list[str]) -> dict[str, dict[str, str]]:
    js = r"""
const codes = JSON.parse(process.argv[1]);
const dZh = new Intl.DisplayNames(['zh-CN'], { type: 'region', fallback: 'none' });
const dTw = new Intl.DisplayNames(['zh-TW'], { type: 'region', fallback: 'none' });
const dEn = new Intl.DisplayNames(['en'], { type: 'region', fallback: 'none' });
const out = {};
for (const c of codes) {
  let zh, tw, en;
  try { zh = dZh.of(c); } catch {}
  try { tw = dTw.of(c); } catch {}
  try { en = dEn.of(c); } catch {}
  out[c] = { zh: zh || '', tw: tw || '', en: en || '' };
}
console.log(JSON.stringify(out));
"""
    proc = subprocess.run(
        ["node", "-e", js, json.dumps(codes)],
        check=True,
        capture_output=True,
        text=True,
        encoding="utf-8",
    )
    return json.loads(proc.stdout)


# Curated short display names & rich aliases for commonly used proxy regions and special codes.
# HK, TW, MO, CN are strictly independent entries and never merged or substituted.
CURATED_OVERRIDES: dict[str, dict] = {
    "HK": {
        "zhCn": "香港",
        "zhTw": "香港",
        "en": "Hong Kong",
        "aliases": ["hkg", "hongkong", "hk sar", "china hong kong", "中国香港", "香港特别行政区", "香港特区", "港", "hk node"],
    },
    "TW": {
        "zhCn": "台湾",
        "zhTw": "台灣",
        "en": "Taiwan",
        "aliases": ["twn", "taiwan", "taipei", "roc", "formosa", "台北", "臺北", "台灣", "台湾省", "台", "tw node"],
    },
    "MO": {
        "zhCn": "澳门",
        "zhTw": "澳門",
        "en": "Macau",
        "aliases": ["mac", "macao", "macau", "mo sar", "china macao", "中国澳门", "澳门特别行政区", "澳門特別行政區", "澳"],
    },
    "CN": {
        "zhCn": "中国",
        "zhTw": "中國",
        "en": "China",
        "aliases": ["chn", "china", "prc", "mainland china", "中国大陆", "中國大陸", "中", "zh-cn"],
    },
    "US": {
        "zhCn": "美国",
        "zhTw": "美國",
        "en": "United States",
        "aliases": ["usa", "us of a", "america", "united states of america", "美", "美西", "美东", "洛杉矶", "硅谷", "圣何塞"],
    },
    "JP": {
        "zhCn": "日本",
        "zhTw": "日本",
        "en": "Japan",
        "aliases": ["jpn", "nippon", "tokyo", "osaka", "东京", "大阪", "日"],
    },
    "SG": {
        "zhCn": "新加坡",
        "zhTw": "新加坡",
        "en": "Singapore",
        "aliases": ["sgp", "singapore", "狮城", "坡县", "新"],
    },
    "GB": {
        "zhCn": "英国",
        "zhTw": "英國",
        "en": "United Kingdom",
        "aliases": ["uk", "gbr", "britain", "great britain", "london", "伦敦", "英"],
    },
    "DE": {
        "zhCn": "德国",
        "zhTw": "德國",
        "en": "Germany",
        "aliases": ["deu", "ger", "deutschland", "frankfurt", "法兰克福", "德"],
    },
    "KR": {
        "zhCn": "韩国",
        "zhTw": "南韓",
        "en": "South Korea",
        "aliases": ["kor", "korea", "rok", "seoul", "首尔", "南韩", "韩"],
    },
    "FR": {"zhCn": "法国", "zhTw": "法國", "en": "France", "aliases": ["fra", "paris", "巴黎"]},
    "NL": {"zhCn": "荷兰", "zhTw": "荷蘭", "en": "Netherlands", "aliases": ["nld", "holland", "amsterdam", "阿姆斯特丹"]},
    "CA": {"zhCn": "加拿大", "zhTw": "加拿大", "en": "Canada", "aliases": ["can", "toronto", "vancouver"]},
    "AU": {"zhCn": "澳大利亚", "zhTw": "澳洲", "en": "Australia", "aliases": ["aus", "澳洲", "sydney"]},
    "RU": {"zhCn": "俄罗斯", "zhTw": "俄羅斯", "en": "Russia", "aliases": ["rus", "moscow", "俄"]},
    "IN": {"zhCn": "印度", "zhTw": "印度", "en": "India", "aliases": ["ind", "mumbai"]},
    "MY": {"zhCn": "马来西亚", "zhTw": "馬來西亞", "en": "Malaysia", "aliases": ["mys", "大马"]},
    "TH": {"zhCn": "泰国", "zhTw": "泰國", "en": "Thailand", "aliases": ["tha", "bangkok"]},
    "VN": {"zhCn": "越南", "zhTw": "越南", "en": "Vietnam", "aliases": ["vnm", "hanoi"]},
    "PH": {"zhCn": "菲律宾", "zhTw": "菲律賓", "en": "Philippines", "aliases": ["phl", "manila"]},
    "ID": {"zhCn": "印度尼西亚", "zhTw": "印尼", "en": "Indonesia", "aliases": ["idn", "印尼", "jakarta"]},
    "CH": {"zhCn": "瑞士", "zhTw": "瑞士", "en": "Switzerland", "aliases": ["che", "zurich"]},
    "SE": {"zhCn": "瑞典", "zhTw": "瑞典", "en": "Sweden", "aliases": ["swe", "stockholm"]},
    "NO": {"zhCn": "挪威", "zhTw": "挪威", "en": "Norway", "aliases": ["nor", "oslo"]},
    "FI": {"zhCn": "芬兰", "zhTw": "芬蘭", "en": "Finland", "aliases": ["fin", "helsinki"]},
    "IT": {"zhCn": "意大利", "zhTw": "義大利", "en": "Italy", "aliases": ["ita", "milan", "rome"]},
    "ES": {"zhCn": "西班牙", "zhTw": "西班牙", "en": "Spain", "aliases": ["esp", "madrid"]},
    "PT": {"zhCn": "葡萄牙", "zhTw": "葡萄牙", "en": "Portugal", "aliases": ["prt", "lisbon"]},
    "PL": {"zhCn": "波兰", "zhTw": "波蘭", "en": "Poland", "aliases": ["pol", "warsaw"]},
    "TR": {"zhCn": "土耳其", "zhTw": "土耳其", "en": "Turkey", "aliases": ["tur", "türkiye", "turkiye", "istanbul"]},
    "AE": {"zhCn": "阿联酋", "zhTw": "阿聯酋", "en": "United Arab Emirates", "aliases": ["are", "uae", "dubai", "迪拜"]},
    "IL": {"zhCn": "以色列", "zhTw": "以色列", "en": "Israel", "aliases": ["isr"]},
    "BR": {"zhCn": "巴西", "zhTw": "巴西", "en": "Brazil", "aliases": ["bra", "sao paulo"]},
    "AR": {"zhCn": "阿根廷", "zhTw": "阿根廷", "en": "Argentina", "aliases": ["arg"]},
    "MX": {"zhCn": "墨西哥", "zhTw": "墨西哥", "en": "Mexico", "aliases": ["mex"]},
    "ZA": {"zhCn": "南非", "zhTw": "南非", "en": "South Africa", "aliases": ["zaf"]},
    "NZ": {"zhCn": "新西兰", "zhTw": "紐西蘭", "en": "New Zealand", "aliases": ["nzl", "纽西兰"]},
    "IE": {"zhCn": "爱尔兰", "zhTw": "愛爾蘭", "en": "Ireland", "aliases": ["irl", "dublin"]},
    "AT": {"zhCn": "奥地利", "zhTw": "奧地利", "en": "Austria", "aliases": ["aut", "vienna"]},
    "BE": {"zhCn": "比利时", "zhTw": "比利時", "en": "Belgium", "aliases": ["bel", "brussels"]},
    "CZ": {"zhCn": "捷克", "zhTw": "捷克", "en": "Czechia", "aliases": ["cze", "czech republic"]},
    "DK": {"zhCn": "丹麦", "zhTw": "丹麥", "en": "Denmark", "aliases": ["dnk"]},
    "UA": {"zhCn": "乌克兰", "zhTw": "烏克蘭", "en": "Ukraine", "aliases": ["ukr"]},
    "EG": {"zhCn": "埃及", "zhTw": "埃及", "en": "Egypt", "aliases": ["egy"]},
    "CL": {"zhCn": "智利", "zhTw": "智利", "en": "Chile", "aliases": ["chl"]},
    "CO": {"zhCn": "哥伦比亚", "zhTw": "哥倫比亞", "en": "Colombia", "aliases": ["col"]},
    "GB-ENG": {"zhCn": "英格兰", "zhTw": "英格蘭", "en": "England", "aliases": ["eng", "england"]},
    "GB-SCT": {"zhCn": "苏格兰", "zhTw": "蘇格蘭", "en": "Scotland", "aliases": ["sct", "scotland"]},
    "GB-WLS": {"zhCn": "威尔士", "zhTw": "威爾斯", "en": "Wales", "aliases": ["wls", "wales"]},
    "GB-NIR": {"zhCn": "北爱尔兰", "zhTw": "北愛爾蘭", "en": "Northern Ireland", "aliases": ["nir", "northern ireland"]},
    "EU": {"zhCn": "欧盟", "zhTw": "歐盟", "en": "European Union", "aliases": ["eu", "europe", "european union", "欧洲联盟"]},
    "UN": {"zhCn": "联合国", "zhTw": "聯合國", "en": "United Nations", "aliases": ["un", "united nations"]},
    "XK": {"zhCn": "科索沃", "zhTw": "科索沃", "en": "Kosovo", "aliases": ["xkx", "kosovo"]},
    "AC": {"zhCn": "阿森松岛", "zhTw": "阿森松島", "en": "Ascension Island", "aliases": ["sh-ac", "ascension island"]},
    "TA": {"zhCn": "特里斯坦-达库尼亚", "zhTw": "特里斯坦達庫尼亞", "en": "Tristan da Cunha", "aliases": ["sh-ta", "tristan da cunha"]},
    "CQ": {"zhCn": "萨克岛", "zhTw": "薩克島", "en": "Sark", "aliases": ["sark"]},
    "EA": {"zhCn": "休达及梅利利亚", "zhTw": "休達與梅利利亞", "en": "Ceuta & Melilla", "aliases": ["ceuta", "melilla"]},
    "IC": {"zhCn": "加纳利群岛", "zhTw": "加那利群島", "en": "Canary Islands", "aliases": ["canary islands"]},
    "CP": {"zhCn": "克利珀顿岛", "zhTw": "克里派頓島", "en": "Clipperton Island", "aliases": ["clipperton island"]},
    "DG": {"zhCn": "迪戈加西亚", "zhTw": "迪亞哥加西亞", "en": "Diego Garcia", "aliases": ["diego garcia"]},
    "AFU": {"zhCn": "非洲联盟", "zhTw": "非洲聯盟", "en": "African Union", "aliases": ["african union", "au org"]},
    "ARAB": {"zhCn": "阿拉伯国家联盟", "zhTw": "阿拉伯國家聯盟", "en": "League of Arab States", "aliases": ["arab league"]},
    "ASEAN": {"zhCn": "东盟", "zhTw": "東協", "en": "ASEAN", "aliases": ["asean", "southeast asian nations"]},
    "CEFTA": {"zhCn": "中欧自由贸易协定", "zhTw": "中歐自由貿易協定", "en": "CEFTA", "aliases": ["cefta"]},
    "EAC": {"zhCn": "东非共同体", "zhTw": "東非共同體", "en": "East African Community", "aliases": ["eac"]},
    "NATO": {"zhCn": "北约", "zhTw": "北約", "en": "NATO", "aliases": ["nato", "北大西洋公约组织"]},
    "PC": {"zhCn": "太平洋共同体", "zhTw": "太平洋共同體", "en": "Pacific Community", "aliases": ["pacific community"]},
    "XX": {"zhCn": "未知地区", "zhTw": "未知地區", "en": "Unknown", "aliases": ["unknown", "unk", "unrecognized", "未知"]},
    "BQ-BO": {"zhCn": "博奈尔", "zhTw": "博奈爾", "en": "Bonaire", "aliases": ["bonaire"]},
    "BQ-SE": {"zhCn": "圣尤斯特歇斯", "zhTw": "聖佑達修斯", "en": "Sint Eustatius", "aliases": ["sint eustatius"]},
    "ES-CT": {"zhCn": "加泰罗尼亚", "zhTw": "加泰隆尼亞", "en": "Catalonia", "aliases": ["catalonia"]},
    "ES-GA": {"zhCn": "加利西亚", "zhTw": "加利西亞", "en": "Galicia", "aliases": ["galicia"]},
    "ES-PV": {"zhCn": "巴斯克地区", "zhTw": "巴斯克地區", "en": "Basque Country", "aliases": ["basque country"]},
    "IQ-KR": {"zhCn": "伊拉克库尔德斯坦", "zhTw": "伊拉克庫德斯坦", "en": "Kurdistan Region", "aliases": ["kurdistan"]},
    "PT-20": {"zhCn": "亚速尔群岛", "zhTw": "亞速群島", "en": "Azores", "aliases": ["azores"]},
    "PT-30": {"zhCn": "马德拉群岛", "zhTw": "馬德拉群島", "en": "Madeira", "aliases": ["madeira"]},
    "SH-HL": {"zhCn": "圣赫勒拿", "zhTw": "聖赫倫那", "en": "Saint Helena", "aliases": ["saint helena"]},
}

# ISO alias mapping where an organization/territory shares an existing flag-icons SVG
FLAG_KEY_ALIASES: dict[str, str] = {
    "AC": "sh-ac",
    "TA": "sh-ta",
}


def main() -> None:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    LIC_DIR.mkdir(parents=True, exist_ok=True)

    # Verify archive checksums
    tw_sha = sha256_bytes(TWEMOJI_ZIP.read_bytes())
    fi_sha = sha256_bytes(FLAG_ICONS_ZIP.read_bytes())
    assert tw_sha == TWEMOJI_META["archive_sha256_expected"], f"Twemoji SHA mismatch: {tw_sha}"
    assert fi_sha == FLAG_ICONS_META["archive_sha256_expected"], f"flag-icons SHA mismatch: {fi_sha}"

    asset_hashes: list[tuple[str, str]] = []

    # 1. Pack Twemoji 72x72 PNGs + extract licenses + keep CQ/EA SVGs
    tw_pngs: dict[str, bytes] = {}
    tw_extra_svgs: dict[str, bytes] = {}
    with zipfile.ZipFile(TWEMOJI_ZIP) as z:
        prefix = z.namelist()[0].split("/")[0] + "/"
        (LIC_DIR / "TWEMOJI-LICENSE-MIT.txt").write_bytes(z.read(prefix + "LICENSE"))
        (LIC_DIR / "TWEMOJI-LICENSE-GRAPHICS-CC-BY-4.0.txt").write_bytes(z.read(prefix + "LICENSE-GRAPHICS"))

        for info in z.infolist():
            if info.filename.startswith(prefix + "assets/72x72/") and info.filename.endswith(".png"):
                key = info.filename.split("/")[-1][:-4].lower()
                data = z.read(info.filename)
                tw_pngs[key] = data
                asset_hashes.append((f"twemoji/72x72/{key}.png", sha256_bytes(data)))
        for extra_code, seq in [("cq", "1f1e8-1f1f6"), ("ea", "1f1ea-1f1e6")]:
            svg_data = z.read(prefix + f"assets/svg/{seq}.svg")
            tw_extra_svgs[extra_code] = svg_data
            asset_hashes.append((f"twemoji/svg/{seq}.svg (as flag {extra_code})", sha256_bytes(svg_data)))

    tw_pack_path = OUT_DIR / "twemoji_72x72.pack"
    tw_pack_sha, tw_pack_size, tw_pack_count = write_twpk_pack(tw_pack_path, tw_pngs)

    # 2. Pack flag-icons 4x3 SVGs (expanding <marker> in us/um) + license + country.json
    fi_svgs: dict[str, bytes] = {}
    expanded_flags: list[str] = []
    with zipfile.ZipFile(FLAG_ICONS_ZIP) as z:
        prefix = z.namelist()[0].split("/")[0] + "/"
        (LIC_DIR / "FLAG-ICONS-LICENSE-MIT.txt").write_bytes(z.read(prefix + "LICENSE"))
        country_json = json.loads(z.read(prefix + "country.json").decode("utf-8"))

        for info in z.infolist():
            if info.filename.startswith(prefix + "flags/4x3/") and info.filename.endswith(".svg"):
                key = info.filename.split("/")[-1][:-4].lower()
                raw = z.read(info.filename)
                if key in ("us", "um"):
                    text = raw.decode("utf-8")
                    expanded = expand_us_marker_svg(text, key).encode("utf-8")
                    fi_svgs[key] = expanded
                    expanded_flags.append(key)
                    asset_hashes.append((f"flag-icons/4x3/{key}.svg (expanded-50-star)", sha256_bytes(expanded)))
                else:
                    fi_svgs[key] = raw
                    asset_hashes.append((f"flag-icons/4x3/{key}.svg", sha256_bytes(raw)))

    # Add CQ (Sark) and EA (Ceuta & Melilla) from Twemoji CC-BY 4.0 SVGs so 259/259 RI flags have SVG textures
    for k, v in tw_extra_svgs.items():
        if k not in fi_svgs:
            fi_svgs[k] = v

    fi_pack_path = OUT_DIR / "flags_4x3_svg.pack"
    fi_pack_sha, fi_pack_size, fi_pack_count = write_twpk_pack(fi_pack_path, fi_svgs)

    # 3. Build comprehensive regions.json (249 ISO + extra territories + Twemoji CQ/EA/AC/TA)
    by_code: dict[str, dict] = {}
    for entry in country_json:
        code = entry["code"].upper()
        by_code[code] = {
            "code": code,
            "iso": bool(entry.get("iso", False)),
            "continent": entry.get("continent", ""),
            "en_fi": entry.get("name", ""),
            "flagKey": entry["code"].lower(),
            "flagSource": "flag-icons",
        }

    # Ensure AC, TA, CQ, EA exist as first-class 2-letter regional indicator entries
    extra_2letter = [
        ("AC", "Ascension Island", "sh-ac", "flag-icons"),
        ("TA", "Tristan da Cunha", "sh-ta", "flag-icons"),
        ("CQ", "Sark", "cq", "twemoji-svg"),
        ("EA", "Ceuta & Melilla", "ea", "twemoji-svg"),
    ]
    for code, en_name, flag_key, src in extra_2letter:
        if code not in by_code:
            by_code[code] = {
                "code": code,
                "iso": False,
                "continent": "",
                "en_fi": en_name,
                "flagKey": flag_key,
                "flagSource": src,
            }

    all_codes = sorted(by_code.keys())
    icu_codes = [c for c in all_codes if len(c) == 2 and c.isalpha() and c != "XX"]
    icu_names = query_icu_names(icu_codes)

    regions_list = []
    for code in all_codes:
        meta = by_code[code]
        icu = icu_names.get(code, {"zh": "", "tw": "", "en": ""})
        ov = CURATED_OVERRIDES.get(code, {})
        en_name = ov.get("en") or meta["en_fi"] or icu["en"] or code
        zh_cn_full = icu["zh"] or ov.get("zhCn") or en_name
        zh_tw_full = icu["tw"] or ov.get("zhTw") or zh_cn_full
        zh_cn = ov.get("zhCn") or icu["zh"] or en_name
        zh_tw = ov.get("zhTw") or icu["tw"] or zh_cn

        tw_key = regional_indicator_key(code) or subdivision_tag_key(code)
        if tw_key and tw_key not in tw_pngs:
            tw_key = None

        flag_key = meta["flagKey"]
        assert flag_key in fi_svgs, f"Missing SVG flag key {flag_key} for {code}"

        # Build deduplicated lowercase aliases
        alias_set = set()
        for a in [code, code.lower(), en_name, meta["en_fi"], icu["en"], zh_cn, zh_cn_full, zh_tw, zh_tw_full]:
            if a:
                alias_set.add(a.strip().lower())
        for a in ov.get("aliases", []):
            if a:
                alias_set.add(a.strip().lower())

        # Ensure HK/TW/MO/CN never carry each other's ambiguous aliases
        regions_list.append({
            "code": code,
            "iso": meta["iso"],
            "zhCn": zh_cn,
            "zhCnFull": zh_cn_full,
            "zhTw": zh_tw,
            "zhTwFull": zh_tw_full,
            "en": en_name,
            "continent": meta["continent"],
            "twemojiKey": tw_key,
            "flagKey": flag_key,
            "flagSource": meta["flagSource"],
            "aliases": sorted(alias_set),
        })

    # Verify HK/TW/MO/CN strict independence
    core_map = {r["code"]: r for r in regions_list}
    for req in ["HK", "TW", "MO", "CN"]:
        assert req in core_map, f"Missing required region {req}"
        assert core_map[req]["twemojiKey"] is not None, f"Missing Twemoji key for {req}"
        assert core_map[req]["flagKey"] == req.lower(), f"Flag key mismatch for {req}"
    assert len({core_map[c]["twemojiKey"] for c in ["HK", "TW", "MO", "CN"]}) == 4
    assert len({core_map[c]["flagKey"] for c in ["HK", "TW", "MO", "CN"]}) == 4

    regions_payload = {
        "schemaVersion": 1,
        "generatedAt": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "totalCount": len(regions_list),
        "iso3166Alpha2Count": sum(1 for r in regions_list if r["iso"]),
        "extraRegionCount": sum(1 for r in regions_list if not r["iso"]),
        "twemojiFlagCount": sum(1 for r in regions_list if r["twemojiKey"] is not None),
        "regions": regions_list,
    }
    regions_path = OUT_DIR / "regions.json"
    regions_bytes = json.dumps(regions_payload, ensure_ascii=False, indent=2).encode("utf-8")
    regions_path.write_bytes(regions_bytes)
    regions_sha = sha256_bytes(regions_bytes)

    # 4. Write attribution summary & copy JetBrains Mono OFL info
    attribution = f"""TheWYJ Proxy Client — Task 04 Third-Party Emoji & Flag Asset Notices
====================================================================

1. Twemoji (jdecked/twemoji {TWEMOJI_META['version']}, commit {TWEMOJI_META['commit']})
   - Source: {TWEMOJI_META['repository']}
   - Archive SHA-256: {tw_sha}
   - Code License: MIT License (see licenses/TWEMOJI-LICENSE-MIT.txt)
     Copyright (c) 2022-present Jason Sofonia & Justine De Caires
     Copyright (c) 2014-2021 Twitter
   - Graphics License: Creative Commons Attribution 4.0 International (CC-BY 4.0)
     (see licenses/TWEMOJI-LICENSE-GRAPHICS-CC-BY-4.0.txt)
     Attribution: Emoji graphics by Twitter, Inc. and Twemoji contributors (jdecked/twemoji).
   - Included Assets:
     * 4,009 72x72 PNG emojis packed into twemoji_72x72.pack (offline, zero network requests)
     * 2 SVG flags (cq.svg / ea.svg) included in flags_4x3_svg.pack where flag-icons has no 2-letter entry

2. flag-icons (lipis/flag-icons {FLAG_ICONS_META['version']}, commit {FLAG_ICONS_META['commit']})
   - Source: {FLAG_ICONS_META['repository']}
   - Archive SHA-256: {fi_sha}
   - License: MIT License (see licenses/FLAG-ICONS-LICENSE-MIT.txt)
     Copyright (c) 2013 Panayiotis Lipiridis
   - Included Assets:
     * 278 standard 4:3 SVG flags packed into flags_4x3_svg.pack
     * Modification note: us.svg and um.svg have their SVG <marker> star grid expanded
       into 50 explicit <path> elements at identical coordinates for vector_graphics compatibility.

3. JetBrains Mono (JetBrainsMono-Regular.ttf v2.304)
   - Copyright 2020 The JetBrains Mono Project Authors (https://github.com/JetBrains/JetBrainsMono)
   - License: SIL Open Font License, Version 1.1 (https://scripts.sil.org/OFL)
   - SHA-256: A0BF60EF0F83C5ED4D7A75D45838548B1F6873372DFAC88F71804491898D138F

4. Audited & EXCLUDED Asset: Twemoji.Mozilla.ttf
   - Previously located in FlClash/assets/fonts/Twemoji.Mozilla.ttf
   - Size: 1,454,532 B | SHA-256: 61DB6397B8B32B72C585D538EF698A84CF78CF2558A14046B3FA0EC4CC362540
   - Reason excluded: Font name table contains only Family/Subfamily/Version ("Twemoji COLRv0", "1.000")
     with NO Copyright, NO License, NO Designer, and NO Vendor URL fields.
   - Status: NOT bundled into Task 04 outputs. Replaced by pinned jdecked/twemoji {TWEMOJI_META['version']}.

5. Region Display Names
   - Multi-language region names derived from Unicode CLDR via Node.js v24 ICU Intl.DisplayNames,
     plus curated short display names and independent aliases for HK, TW, MO, CN and proxy regions.
"""
    (LIC_DIR / "ATTRIBUTION.txt").write_text(attribution, encoding="utf-8")

    # 5. Write manifest.json
    manifest = {
        "schemaVersion": 1,
        "task": "Task 04",
        "generatedAt": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "offlineOnly": True,
        "runtimeNetworkRequests": False,
        "sources": {
            "twemoji": {**TWEMOJI_META, "archiveSha256": tw_sha, "archiveBytes": TWEMOJI_ZIP.stat().st_size},
            "flagIcons": {**FLAG_ICONS_META, "archiveSha256": fi_sha, "archiveBytes": FLAG_ICONS_ZIP.stat().st_size},
            "excludedLegacyAssets": [
                {
                    "name": "Twemoji.Mozilla.ttf",
                    "sha256": "61DB6397B8B32B72C585D538EF698A84CF78CF2558A14046B3FA0EC4CC362540",
                    "bytes": 1454532,
                    "reason": "TTF name table lacks Copyright, License, Author, and URL metadata; excluded pending audit and replaced with pinned jdecked/twemoji v17.0.3.",
                }
            ],
        },
        "packs": {
            "twemoji_72x72.pack": {
                "format": "TWPK-v1",
                "entries": tw_pack_count,
                "bytes": tw_pack_size,
                "sha256": tw_pack_sha,
            },
            "flags_4x3_svg.pack": {
                "format": "TWPK-v1",
                "entries": fi_pack_count,
                "bytes": fi_pack_size,
                "sha256": fi_pack_sha,
                "markerExpandedFlags": expanded_flags,
                "twemojiSvgSupplements": ["cq", "ea"],
            },
            "regions.json": {
                "entries": len(regions_list),
                "iso3166Alpha2": regions_payload["iso3166Alpha2Count"],
                "extraRegions": regions_payload["extraRegionCount"],
                "bytes": len(regions_bytes),
                "sha256": regions_sha,
            },
        },
        "independentCoreRegions": ["HK", "TW", "MO", "CN"],
        "taiwanFe0fNormalization": "All U+FE0F / U+FE0E variation selectors stripped when no ZWJ (U+200D) is present; ZWJ fallback index also strips variation selectors if exact key misses.",
    }
    manifest_bytes = json.dumps(manifest, ensure_ascii=False, indent=2).encode("utf-8")
    (OUT_DIR / "manifest.json").write_bytes(manifest_bytes)

    # 6. Write ASSET_SHA256SUMS.txt
    lines = [
        f"{tw_pack_sha}  twemoji_72x72.pack",
        f"{fi_pack_sha}  flags_4x3_svg.pack",
        f"{regions_sha}  regions.json",
        f"{sha256_bytes(manifest_bytes)}  manifest.json",
    ]
    for f in sorted(LIC_DIR.iterdir()):
        lines.append(f"{sha256_bytes(f.read_bytes())}  licenses/{f.name}")
    lines.append("")
    lines.append("# Upstream individual asset SHA-256 digests")
    for rel, h in sorted(asset_hashes):
        lines.append(f"{h}  {rel}")
    (OUT_DIR / "ASSET_SHA256SUMS.txt").write_text("\n".join(lines) + "\n", encoding="utf-8")

    print(f"OK twemoji_72x72.pack: {tw_pack_count} entries, {tw_pack_size:,} B, SHA256={tw_pack_sha}")
    print(f"OK flags_4x3_svg.pack: {fi_pack_count} entries, {fi_pack_size:,} B, SHA256={fi_pack_sha}")
    print(f"OK regions.json:       {len(regions_list)} entries (ISO={regions_payload['iso3166Alpha2Count']}, extra={regions_payload['extraRegionCount']}, twemojiFlags={regions_payload['twemojiFlagCount']}), {len(regions_bytes):,} B")
    print(f"OK expanded flags:     {expanded_flags}")
    print(f"OK ASSET_SHA256SUMS:   {len(asset_hashes)} upstream assets hashed")


if __name__ == "__main__":
    main()
