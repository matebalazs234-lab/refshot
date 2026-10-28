#!/usr/bin/env python3
"""Search a Refshot reference library from Claude Code.

An MCP server over stdio (no arguments) and a small CLI (`search`, `get`, `overview`).
It reads what Refshot writes and never changes it: `index.jsonl` plus the `.json`
sidecar beside each image. Standard library only, Python 3.9+.

Library folder: $REFSHOT_LIBRARY, else Refshot's own setting, else ~/References.
"""

from __future__ import annotations

import argparse
import base64
import json
import math
import os
import plistlib
import re
import subprocess
import sys
import unicodedata
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple
from urllib.parse import unquote, urlparse

VERSION = "1.0.0"
PREFS = Path.home() / "Library/Preferences/hu.matebalazs.refshot.plist"
CACHE = Path.home() / "Library/Caches/refshot-mcp"

TYPES = [
    "UI element", "Layout", "Product idea", "Illustration", "Typography", "Color palette",
    "Motion", "Copywriting", "Photography", "Branding", "Data viz", "Other",
]

# Words people use for a type, mapped to Refshot's names. Used by the `types` filter only.
TYPE_ALIASES = {
    "ui": "UI element", "component": "UI element", "components": "UI element", "element": "UI element",
    "layout": "Layout", "layouts": "Layout", "page": "Layout", "landing": "Layout",
    "product": "Product idea", "idea": "Product idea", "ideas": "Product idea",
    "illustration": "Illustration", "illustrations": "Illustration", "art": "Illustration",
    "typography": "Typography", "type": "Typography", "font": "Typography", "fonts": "Typography",
    "color": "Color palette", "colour": "Color palette", "palette": "Color palette", "colors": "Color palette",
    "motion": "Motion", "animation": "Motion",
    "copy": "Copywriting", "copywriting": "Copywriting", "text": "Copywriting",
    "photo": "Photography", "photos": "Photography", "photography": "Photography",
    "branding": "Branding", "brand": "Branding", "logo": "Branding",
    "dataviz": "Data viz", "chart": "Data viz", "charts": "Data viz", "data": "Data viz", "dashboard": "Data viz",
    "other": "Other",
}

# Field weights for text search: what Haiku chose as type and style counts most.
FIELDS = (("types", 5.0), ("style", 4.0), ("liked", 4.0), ("title", 3.0), ("tags", 3.0), ("kind", 3.0),
          ("mood", 2.5), ("subject", 2.0), ("note", 1.0), ("source", 1.0))
TOP_WEIGHT = 5.0

STOPWORDS = set("""
a an and or the for of in on with to at by from as is are be my me i we our your some any all this that these those
use using want need find show give get look looks like similar style styles styled stuff something things kind sort
reference references ref refs screenshot screenshots shot shots image images picture pictures library saved inspiration
""".split())

# Rough anchors for color words in a query, matched by perceptual distance to measured swatches.
NAMED_COLORS = {
    "red": "#E53935", "crimson": "#C62828", "maroon": "#7B1F1F", "coral": "#FF7F50", "salmon": "#FA8072",
    "orange": "#FB8C00", "peach": "#FFCBA4", "apricot": "#FBCEB1", "terracotta": "#C8603F", "rust": "#B7472A",
    "yellow": "#FDD835", "gold": "#D4AF37", "mustard": "#D9A520", "cream": "#F5EEDC", "beige": "#E8DCC4",
    "sand": "#D8C3A0", "brown": "#6D4C41", "tan": "#C8A27C", "olive": "#7A7A2E", "lime": "#C0E040",
    "green": "#43A047", "sage": "#A3B899", "mint": "#A8E6CF", "emerald": "#2E9D6A", "forest": "#2E5233",
    "teal": "#00897B", "turquoise": "#40C9C0", "cyan": "#00ACC1", "aqua": "#6ED3E0", "blue": "#1E88E5",
    "sky": "#87CEEB", "navy": "#1A237E", "cobalt": "#0047AB", "indigo": "#3F51B5", "purple": "#8E24AA",
    "violet": "#7F52C8", "lavender": "#C8B6E2", "lilac": "#C8A2C8", "magenta": "#D81B60", "pink": "#EC407A",
    "rose": "#E8A0B0", "blush": "#F2C6C2", "black": "#111111", "charcoal": "#2E2E2E", "gray": "#9E9E9E",
    "grey": "#9E9E9E", "silver": "#C7C7C7", "white": "#FAFAFA", "ivory": "#FBF8EF", "offwhite": "#F4F1EA",
}
# CIEDE2000 reach: a hex means that shade (lighter peach #FFE4CC is 9.9 from #F6C29A, cream is 18.8);
# a word means the family (blue reaches #2563EB at 14, lavender stays clear of white at 23).
NAMED_COLOR_DISTANCE = 18.0
DEFAULT_COLOR_DISTANCE = 12.0

INSTRUCTIONS = """\
The user's personal design reference library: screenshots they saved with Refshot (usually ~/References), \
each classified by type (UI element, Layout, Product idea, Illustration, Typography, Color palette, \
Motion, Copywriting, Photography, Branding, Data viz, Other), style words, mood and tags, with colors \
measured from the pixels.

When the user mentions their references, refs, moodboard, inspiration, saved screenshots or "my library" \
(e.g. "use my references for pastel editorial illustration"), call search_references with the \
descriptive words as `query`, plus `types` or `color` when obvious. Then look at the best matches with \
get_reference(include_image=true) before designing, ground choices in what the images actually show, \
and say which references you used. If nothing matches, library_overview lists the vocabulary that exists. \
Private shots are left out unless the user explicitly asks for them.\
"""


# MARK: Text


def fold(text: str) -> str:
    """Lowercase without accents, so "Kávé" finds "kave"."""
    decomposed = unicodedata.normalize("NFKD", text)
    return "".join(c for c in decomposed if not unicodedata.combining(c)).lower()


def stem(token: str) -> str:
    if len(token) > 4 and token.endswith("ies"):
        return token[:-3] + "y"
    if len(token) > 4 and token.endswith(("ches", "shes", "sses", "xes", "zes")):
        return token[:-2]
    if len(token) > 3 and token.endswith("s") and not token.endswith(("ss", "us", "is")):
        return token[:-1]
    return token


def tokens(text: str) -> List[str]:
    return [stem(t) for t in re.findall(r"[a-z0-9]+", fold(text))]


def query_terms(query: str) -> List[str]:
    seen: List[str] = []
    for raw in re.findall(r"[a-z0-9]+", fold(query)):
        if raw in STOPWORDS:
            continue
        term = stem(raw)
        if term not in seen:
            seen.append(term)
    return seen


def token_match(term: str, field_tokens: List[str]) -> float:
    """1 for the same word, 0.6 when one is a prefix of the other ("photo" / "photography")."""
    best = 0.0
    for token in field_tokens:
        if token == term:
            return 1.0
        short, long = (term, token) if len(term) <= len(token) else (token, term)
        if len(short) >= 4 and long.startswith(short):
            best = max(best, 0.6)
        else:
            shared = len(os.path.commonprefix([term, token]))
            if shared >= 6 and shared >= 0.75 * len(short):
                best = max(best, 0.5)
    return best


# MARK: Color


def parse_color(value: str) -> Optional[Tuple[str, Tuple[int, int, int]]]:
    """'#F6C29A', 'f6c29a', '#fc9' or a color word -> (label, rgb)."""
    text = value.strip()
    named = NAMED_COLORS.get(fold(text).replace(" ", "").replace("-", ""))
    if named:
        return text.lower(), hex_to_rgb(named)
    match = re.fullmatch(r"#?([0-9a-fA-F]{6}|[0-9a-fA-F]{3})", text)
    if not match:
        return None
    digits = match.group(1)
    if len(digits) == 3:
        digits = "".join(c * 2 for c in digits)
    return "#" + digits.upper(), hex_to_rgb(digits)


def hex_to_rgb(value: str) -> Tuple[int, int, int]:
    digits = value.lstrip("#")
    return int(digits[0:2], 16), int(digits[2:4], 16), int(digits[4:6], 16)


def srgb_to_lab(rgb: Tuple[int, int, int]) -> Tuple[float, float, float]:
    """sRGB (0-255) to CIE L*a*b* with a D65 white point."""
    def linear(channel: int) -> float:
        c = channel / 255.0
        return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4

    r, g, b = (linear(c) for c in rgb)
    x = (0.4124564 * r + 0.3575761 * g + 0.1804375 * b) / 0.95047
    y = (0.2126729 * r + 0.7151522 * g + 0.0721750 * b) / 1.0
    z = (0.0193339 * r + 0.1191920 * g + 0.9503041 * b) / 1.08883

    def f(t: float) -> float:
        return t ** (1 / 3) if t > (6 / 29) ** 3 else t / (3 * (6 / 29) ** 2) + 4 / 29

    fx, fy, fz = f(x), f(y), f(z)
    return 116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz)


def ciede2000(lab1: Tuple[float, float, float], lab2: Tuple[float, float, float]) -> float:
    """Perceptual color difference (Sharma, Wu & Dalal 2005). About 2 is just visible, 10+ reads as another color."""
    l1, a1, b1 = lab1
    l2, a2, b2 = lab2
    c_bar = (math.hypot(a1, b1) + math.hypot(a2, b2)) / 2
    g = 0.5 * (1 - math.sqrt(c_bar ** 7 / (c_bar ** 7 + 25 ** 7)))
    a1p, a2p = (1 + g) * a1, (1 + g) * a2
    c1p, c2p = math.hypot(a1p, b1), math.hypot(a2p, b2)
    h1p = math.degrees(math.atan2(b1, a1p)) % 360 if (a1p or b1) else 0.0
    h2p = math.degrees(math.atan2(b2, a2p)) % 360 if (a2p or b2) else 0.0

    dl = l2 - l1
    dc = c2p - c1p
    if c1p * c2p == 0:
        dh = 0.0
    else:
        dh = h2p - h1p
        if dh > 180:
            dh -= 360
        elif dh < -180:
            dh += 360
    dh_big = 2 * math.sqrt(c1p * c2p) * math.sin(math.radians(dh / 2))

    l_bar = (l1 + l2) / 2
    cp_bar = (c1p + c2p) / 2
    if c1p * c2p == 0:
        hp_bar = h1p + h2p
    elif abs(h1p - h2p) <= 180:
        hp_bar = (h1p + h2p) / 2
    elif h1p + h2p < 360:
        hp_bar = (h1p + h2p + 360) / 2
    else:
        hp_bar = (h1p + h2p - 360) / 2

    t = (1 - 0.17 * math.cos(math.radians(hp_bar - 30)) + 0.24 * math.cos(math.radians(2 * hp_bar))
         + 0.32 * math.cos(math.radians(3 * hp_bar + 6)) - 0.20 * math.cos(math.radians(4 * hp_bar - 63)))
    d_theta = 30 * math.exp(-(((hp_bar - 275) / 25) ** 2))
    r_c = 2 * math.sqrt(cp_bar ** 7 / (cp_bar ** 7 + 25 ** 7))
    s_l = 1 + 0.015 * (l_bar - 50) ** 2 / math.sqrt(20 + (l_bar - 50) ** 2)
    s_c = 1 + 0.045 * cp_bar
    s_h = 1 + 0.015 * cp_bar * t
    r_t = -math.sin(math.radians(2 * d_theta)) * r_c
    return math.sqrt((dl / s_l) ** 2 + (dc / s_c) ** 2 + (dh_big / s_h) ** 2 + r_t * (dc / s_c) * (dh_big / s_h))


_lab_cache: Dict[str, Tuple[float, float, float]] = {}


def lab_of_hex(value: str) -> Optional[Tuple[float, float, float]]:
    if value not in _lab_cache:
        parsed = parse_color(value)
        if parsed is None:
            return None
        _lab_cache[value] = srgb_to_lab(parsed[1])
    return _lab_cache[value]


def color_match(palette: List[dict], target: Tuple[float, float, float], max_distance: float) -> Optional[dict]:
    """Best swatch within reach. A close color covering much of the image beats a close speck."""
    best: Optional[dict] = None
    for swatch in palette:
        lab = lab_of_hex(str(swatch.get("hex", "")))
        if lab is None:
            continue
        distance = ciede2000(target, lab)
        if distance > max_distance:
            continue
        share = float(swatch.get("share") or 0)
        quality = (1 - distance / max_distance) * (0.5 + 0.5 * math.sqrt(min(share, 0.4) / 0.4))
        if best is None or quality > best["quality"]:
            best = {"quality": quality, "swatch": swatch.get("hex"), "distance": round(distance, 1), "share": share}
    return best


# MARK: Library


def library_root() -> Path:
    env = os.environ.get("REFSHOT_LIBRARY")
    if env:
        return Path(env).expanduser()
    return preference_root(PREFS) or Path.home() / "References"


def preference_root(plist: Path) -> Optional[Path]:
    """Refshot keeps a chosen folder under `libraryRoot` as "~/…" (or, on older systems, an archived NSURL)."""
    try:
        with plist.open("rb") as handle:
            value = plistlib.load(handle).get("libraryRoot")
    except Exception:
        return None
    candidates: List[Any] = [value]
    if isinstance(value, bytes):
        try:
            candidates = plistlib.loads(value).get("$objects", [])
        except Exception:
            return None
    for item in candidates:
        if isinstance(item, str) and item.startswith("file://"):
            return Path(unquote(urlparse(item).path))
        if isinstance(item, str) and item.startswith(("~", "/")):
            return Path(item).expanduser()
    return None


def parse_date(value: Any) -> Optional[datetime]:
    if not isinstance(value, str):
        return None
    try:
        parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return None
    return parsed if parsed.tzinfo else parsed.replace(tzinfo=timezone.utc)


class Ref:
    """One record plus where its files really are and its search text."""

    def __init__(self, record: dict, image: Path, sidecar: Optional[Path]):
        self.record = record
        self.image = image
        self.sidecar = sidecar
        self.id = str(record["id"])
        self.private = record.get("isPrivate") is True
        self.created = parse_date(record.get("createdAt"))
        classification = record.get("classification")
        self.classification = classification if isinstance(classification, dict) else None
        self.palette = [s for s in record.get("palette") or [] if isinstance(s, dict)]
        c = self.classification or {}
        source = record.get("source") if isinstance(record.get("source"), dict) else {}
        self.fields = {
            "types": _strings(c.get("types")),
            "style": _strings(c.get("style")),
            "title": _strings(c.get("title")),
            "tags": _strings(c.get("tags")),
            "mood": _strings(c.get("mood")),
            "subject": _strings(c.get("subject")),
            "note": _strings(c.get("note")),
            "source": _strings([source.get("app"), source.get("windowTitle")]),
            # What the user typed at capture time about the part worth keeping.
            "liked": _strings(record.get("userNote")),
            "kind": ["video recording clip"] if record.get("video") else [],
        }
        self.field_tokens = {name: tokens(" ".join(values)) for name, values in self.fields.items()}
        self.phrase_text = " | ".join(
            fold(v) for name in ("style", "liked", "title", "tags", "mood", "subject") for v in self.fields[name]
        )

    def summary(self) -> dict:
        c = self.classification or {}
        source = self.record.get("source") if isinstance(self.record.get("source"), dict) else {}
        out: Dict[str, Any] = {"id": self.id, "image": str(self.image)}
        if self.record.get("video"):
            # A screen recording: the image is a contact sheet of six frames in order, with timestamps.
            out["video"] = str(self.image.with_suffix(".mp4"))
            out["image_is"] = "contact sheet of 6 frames from the recording, in order, with timestamps"
            if isinstance(self.record.get("durationSeconds"), (int, float)):
                out["duration_seconds"] = round(float(self.record["durationSeconds"]), 1)
        if self.fields["liked"]:
            out["liked"] = self.fields["liked"][0]
        if self.classification:
            for key in ("title", "types", "style", "mood", "subject", "note", "tags"):
                if c.get(key):
                    out[key] = c[key]
        else:
            out["unclassified"] = True
        out["palette"] = [f"{s.get('hex')} {round(float(s.get('share') or 0) * 100)}%" for s in self.palette]
        if self.created:
            out["created"] = self.created.astimezone().strftime("%Y-%m-%d %H:%M")
        where = " - ".join(x for x in (source.get("app"), source.get("windowTitle")) if x)
        if where:
            out["source"] = where
        if self.record.get("pixelWidth"):
            out["size"] = f"{self.record.get('pixelWidth')}x{self.record.get('pixelHeight')}"
        if self.private:
            out["private"] = True
        return out


def _strings(value: Any) -> List[str]:
    if isinstance(value, str):
        return [value] if value else []
    if isinstance(value, list):
        return [v for v in value if isinstance(v, str) and v]
    return []


def _is_record(value: Any) -> bool:
    return isinstance(value, dict) and isinstance(value.get("id"), str) and isinstance(value.get("file"), str)


class Library:
    def __init__(self, root: Path, cache_dir: Path = CACHE):
        self.root = Path(root).expanduser()
        self.cache_dir = cache_dir
        self._sidecars: Dict[str, Tuple[int, Optional[dict]]] = {}

    def refs(self, include_private: bool = False) -> List[Ref]:
        """Every reference whose image exists. A sidecar beats index.jsonl, since it is per image and may be hand-edited."""
        found: Dict[str, Ref] = {}

        index = self.root / "index.jsonl"
        if index.is_file():
            with index.open(encoding="utf-8", errors="replace") as handle:
                for line in handle:
                    try:
                        record = json.loads(line)
                    except ValueError:
                        continue
                    if _is_record(record):
                        image = self._image_in_root(record["file"])
                        if image is not None:
                            found[record["id"]] = Ref(record, image, None)  # later lines win
                        else:
                            found.pop(record["id"], None)

        for sidecar, record in self._sidecar_records():
            image: Optional[Path] = sidecar.with_suffix(".png")  # follows hand moves of image + note
            if not image.is_file():
                image = self._image_in_root(record["file"])
            if image is None:
                continue
            existing = found.get(record["id"])
            if existing is None or existing.sidecar is None or str(sidecar) > str(existing.sidecar):
                found[record["id"]] = Ref(record, image, sidecar)

        refs = [r for r in found.values() if include_private or not r.private]
        refs.sort(key=lambda r: (r.created or datetime.min.replace(tzinfo=timezone.utc), r.id), reverse=True)
        return refs

    def _image_in_root(self, relative: str) -> Optional[Path]:
        """The image a record points at, if it exists and stays inside the library."""
        image = self.root / relative
        try:
            image.resolve().relative_to(self.root.resolve())
        except (OSError, ValueError):
            return None
        return image if image.is_file() else None

    def _sidecar_records(self) -> List[Tuple[Path, dict]]:
        out: List[Tuple[Path, dict]] = []
        if not self.root.is_dir():
            return out
        seen = set()
        for folder, dirs, files in os.walk(self.root):
            dirs[:] = [d for d in dirs if not d.startswith(".")]
            for name in files:
                if not name.endswith(".json") or name.startswith("."):
                    continue
                path = Path(folder) / name
                key = str(path)
                seen.add(key)
                try:
                    mtime = path.stat().st_mtime_ns
                except OSError:
                    continue
                cached = self._sidecars.get(key)
                if cached is None or cached[0] != mtime:
                    try:
                        record = json.loads(path.read_text(encoding="utf-8"))
                    except (OSError, ValueError):
                        record = None
                    cached = (mtime, record if _is_record(record) else None)
                    self._sidecars[key] = cached
                if cached[1] is not None:
                    out.append((path, cached[1]))
        for key in list(self._sidecars):
            if key not in seen:
                del self._sidecars[key]
        return out

    def find(self, ref_id: str, include_private: bool = False) -> Tuple[Optional[Ref], Optional[str]]:
        wanted = ref_id.strip()
        for ref in self.refs(include_private=True):
            if wanted in (ref.id, ref.image.name, ref.image.stem, str(ref.image), ref.record.get("file")):
                if ref.private and not include_private:
                    return None, (f"{ref.id} is a private shot. Pass include_private=true only if the user "
                                  "explicitly asked for their private shots.")
                return ref, None
        return None, f"No reference with id {wanted!r} in {self.root}."

    def thumbnail(self, ref: Ref, max_size: int = 1024) -> Optional[bytes]:
        """A JPEG copy no larger than max_size on its long side, made with macOS `sips` and cached."""
        max_size = max(256, min(int(max_size), 2048))
        target = self.cache_dir / f"{re.sub(r'[^A-Za-z0-9_.-]', '_', ref.id)}_{max_size}.jpg"
        try:
            fresh = target.is_file() and target.stat().st_mtime >= ref.image.stat().st_mtime
            if not fresh:
                self.cache_dir.mkdir(parents=True, exist_ok=True)
                subprocess.run(
                    ["sips", "-s", "format", "jpeg", "-s", "formatOptions", "80", "-Z", str(max_size),
                     str(ref.image), "--out", str(target)],
                    check=True, capture_output=True, timeout=30,
                )
            return target.read_bytes()
        except (OSError, subprocess.SubprocessError):
            return None


# MARK: Search


class SearchError(Exception):
    pass


def canonical_types(values: Any) -> List[str]:
    if values is None:
        return []
    if isinstance(values, str):
        values = [v for v in re.split(r"[,;]", values) if v.strip()]
    out: List[str] = []
    for value in values:
        key = fold(str(value)).strip()
        exact = next((t for t in TYPES if fold(t) == key), None)
        name = exact or TYPE_ALIASES.get(key.replace(" ", "")) or TYPE_ALIASES.get(key)
        if name is None:
            raise SearchError(f"Unknown type {value!r}. Types are: {', '.join(TYPES)}.")
        if name not in out:
            out.append(name)
    return out


def parse_colors(value: Any) -> List[Tuple[str, Tuple[float, float, float]]]:
    if not value:
        return []
    parts = value if isinstance(value, list) else re.split(r"[,;]\s*|\s+(?=#)", str(value))
    out = []
    for part in parts:
        if not str(part).strip():
            continue
        parsed = parse_color(str(part))
        if parsed is None:
            raise SearchError(f"Can't read color {part!r}. Use a hex like #F6C29A or a color word like 'peach'.")
        out.append((parsed[0], srgb_to_lab(parsed[1])))
    return out


def search(library: Library, query: str = "", types: Any = None, color: Any = None, limit: int = 10,
           include_private: bool = False, since: Optional[str] = None,
           max_color_distance: Optional[float] = None) -> dict:
    wanted_types = canonical_types(types)
    colors = parse_colors(color)
    explicit_reach = float(max_color_distance) if max_color_distance else None
    terms = query_terms(query or "")
    limit = max(1, min(int(limit or 10), 50))
    since_date = None
    if since:
        since_date = parse_date(since if "T" in since else since + "T00:00:00")
        if since_date is None:
            raise SearchError(f"Can't read date {since!r}. Use YYYY-MM-DD.")

    refs = library.refs(include_private=include_private)
    scored: List[Tuple[float, Ref, dict]] = []
    for ref in refs:
        if since_date and (ref.created is None or ref.created < since_date):
            continue
        if wanted_types and not set(wanted_types) & set(ref.fields["types"]):
            continue

        why: Dict[str, Any] = {}
        score = 0.0

        if colors:
            matches = []
            for label, lab in colors:
                reach = explicit_reach or (NAMED_COLOR_DISTANCE if not label.startswith("#") else DEFAULT_COLOR_DISTANCE)
                m = color_match(ref.palette, lab, reach)
                if m is None:
                    break
                matches.append((label, m))
            if len(matches) < len(colors):
                continue
            score += sum(m["quality"] for _, m in matches) / len(matches)
            why["color"] = [{"wanted": label, "swatch": m["swatch"], "distance": m["distance"], "share": m["share"]}
                            for label, m in matches]

        if terms:
            text_score, matched, color_words = _text_score(ref, terms)
            if not matched:
                continue
            coverage = len(matched) / len(terms)
            phrase = " ".join(terms)
            if len(terms) > 1 and phrase in " ".join(tokens(ref.phrase_text)):
                text_score += 0.3
            score += text_score * (0.5 + 0.5 * coverage)
            why["matched"] = matched
            missing = [t for t in terms if t not in matched]
            if missing:
                why["missing"] = missing
            if color_words:
                why["color_words"] = color_words

        scored.append((score, ref, why))

    if terms or colors:
        scored.sort(key=lambda item: item[0], reverse=True)  # stable: newest first among equals
    results = []
    for score, ref, why in scored[:limit]:
        item = ref.summary()
        if terms or colors:
            why["score"] = round(score, 3)
        if why:
            item["match"] = why
        results.append(item)

    out: Dict[str, Any] = {
        "library": str(library.root),
        "searched": len(refs),
        "found": len(scored),
        "returned": len(results),
        "results": results,
    }
    if results:
        out["next"] = ("Look at the images before using them: get_reference(id, include_image=true), "
                       "or Read the `image` path.")
    else:
        out["next"] = _empty_hint(library, refs, terms)
    return out


def _text_score(ref: Ref, terms: List[str]) -> Tuple[float, List[str], Dict[str, str]]:
    total = 0.0
    matched: List[str] = []
    color_words: Dict[str, str] = {}
    for term in terms:
        hits = sorted((weight * token_match(term, ref.field_tokens[name]) for name, weight in FIELDS), reverse=True)
        term_score = hits[0] + 0.15 * sum(hits[1:])
        if term in NAMED_COLORS:
            m = color_match(ref.palette, srgb_to_lab(hex_to_rgb(NAMED_COLORS[term])), NAMED_COLOR_DISTANCE)
            if m and m["quality"] * 3.0 > term_score:
                term_score = m["quality"] * 3.0
                color_words[term] = f"{m['swatch']} {round(m['share'] * 100)}% of the image"
        if term_score > 0:
            matched.append(term)
            total += term_score
    return total / (len(terms) * TOP_WEIGHT), matched, color_words


def _empty_hint(library: Library, refs: List[Ref], terms: List[str]) -> str:
    if not library.root.is_dir():
        return f"No library folder at {library.root}. Refshot creates it on the first saved shot."
    if not refs:
        return "The library has no references yet (or only private ones). Save shots with Refshot in Library or Both mode."
    styles = _top([w for r in refs for w in r.fields["style"]], 12)
    return ("Nothing matched. Try fewer or broader words. Common style words here: "
            + ", ".join(word for word, _ in styles) + ". library_overview lists everything.")


def _top(values: List[str], n: int) -> List[Tuple[str, int]]:
    counts: Dict[str, int] = {}
    display: Dict[str, str] = {}
    for value in values:
        key = fold(value).strip()
        if key:
            counts[key] = counts.get(key, 0) + 1
            display.setdefault(key, value.strip())
    ranked = sorted(counts.items(), key=lambda kv: (-kv[1], kv[0]))[:n]
    return [(display[key], count) for key, count in ranked]


def overview(library: Library) -> dict:
    refs = library.refs()
    private = sum(1 for r in library.refs(include_private=True) if r.private)
    dates = [r.created for r in refs if r.created]
    return {
        "library": str(library.root),
        "references": len(refs),
        "private_not_shown": private,
        "unclassified": sum(1 for r in refs if not r.classification),
        "from": min(dates).astimezone().strftime("%Y-%m-%d") if dates else None,
        "to": max(dates).astimezone().strftime("%Y-%m-%d") if dates else None,
        "types": dict(_top([t for r in refs for t in r.fields["types"]], 20)),
        "style_words": dict(_top([w for r in refs for w in r.fields["style"]], 40)),
        "moods": dict(_top([m for r in refs for m in r.fields["mood"]], 20)),
        "tags": dict(_top([t for r in refs for t in r.fields["tags"]], 40)),
        "latest": [{"id": r.id, "title": (r.classification or {}).get("title")} for r in refs[:8]],
    }


def get_references(library: Library, ids: List[str], include_image: bool = False, max_size: int = 1024,
                   include_private: bool = False) -> Tuple[List[dict], List[Tuple[str, bytes]], List[str]]:
    records: List[dict] = []
    images: List[Tuple[str, bytes]] = []
    problems: List[str] = []
    for ref_id in ids[:8]:
        ref, problem = library.find(ref_id, include_private=include_private)
        if ref is None:
            problems.append(problem or ref_id)
            continue
        item = ref.summary()
        if ref.sidecar:
            item["sidecar"] = str(ref.sidecar)
        item["model"] = ref.record.get("model")
        if include_image:
            data = library.thumbnail(ref, max_size)
            if data is None:
                problems.append(f"Couldn't make a preview of {ref.id}; Read {ref.image} instead.")
            else:
                images.append((ref.id, data))
        records.append(item)
    return records, images, problems


# MARK: MCP


TOOLS = [
    {
        "name": "search_references",
        "title": "Search references",
        "description": (
            "Search the user's saved design references (Refshot screenshots) by words, type and color. "
            "`query` matches type, style words, the user's own note on what's worth keeping (`liked`), title, tags, mood, "
            "subject and note (partial matches count; results say "
            "which words matched). `color` matches measured palettes by perceptual distance (CIEDE2000), so close shades "
            "count. With no query and no color it lists the newest. Returns records with absolute image paths; look at "
            "the images (get_reference with include_image) before relying on them."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "query": {"type": "string", "description": "Descriptive words, e.g. 'pastel editorial illustration' or 'dense dashboard dark'."},
                "types": {"type": "array", "items": {"type": "string"},
                          "description": "Keep only these types (any of): " + ", ".join(TYPES) + ". Aliases like 'ui', 'chart', 'logo' work."},
                "color": {"type": "string", "description": "A hex like '#F6C29A', several separated by commas (all must appear), or a color word like 'peach'."},
                "max_color_distance": {"type": "number", "description": "How far a swatch may be from `color` in CIEDE2000 units. Default 12 for a hex, 18 for a color word; 6 is strict."},
                "since": {"type": "string", "description": "Only shots saved on or after this date (YYYY-MM-DD)."},
                "limit": {"type": "integer", "minimum": 1, "maximum": 50, "description": "Default 10."},
                "include_private": {"type": "boolean", "description": "Include private shots. Only when the user explicitly asks for them."},
            },
            "additionalProperties": False,
        },
        "annotations": {"readOnlyHint": True, "openWorldHint": False},
    },
    {
        "name": "get_reference",
        "title": "Get reference",
        "description": (
            "Full details of one or more references by id (or file name), with the image itself when include_image is "
            "true: a JPEG preview, so you can see it without reading files. Use it on the best search results before designing."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "id": {"type": "string", "description": "A reference id, e.g. '2026-10-17_193512', or its file name."},
                "ids": {"type": "array", "items": {"type": "string"}, "maxItems": 8, "description": "Several ids at once (up to 8)."},
                "include_image": {"type": "boolean", "description": "Attach a JPEG preview of each image. Default true."},
                "max_size": {"type": "integer", "minimum": 256, "maximum": 2048, "description": "Preview long side in pixels. Default 1024."},
                "include_private": {"type": "boolean", "description": "Allow private shots. Only when the user explicitly asks for them."},
            },
            "additionalProperties": False,
        },
        "annotations": {"readOnlyHint": True, "openWorldHint": False},
    },
    {
        "name": "library_overview",
        "title": "Reference library overview",
        "description": "What the reference library holds: counts by type, the style words, moods and tags in use, date range and latest shots. Use it to pick search words or when a search finds nothing.",
        "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
        "annotations": {"readOnlyHint": True, "openWorldHint": False},
    },
]


def _text(value: Any) -> dict:
    return {"type": "text", "text": value if isinstance(value, str) else json.dumps(value, ensure_ascii=False)}


def call_tool(library: Library, name: str, args: dict) -> dict:
    try:
        if name == "search_references":
            result = search(
                library, query=args.get("query") or "", types=args.get("types"), color=args.get("color"),
                limit=args.get("limit") or 10, include_private=bool(args.get("include_private")),
                since=args.get("since"), max_color_distance=args.get("max_color_distance"),
            )
            return {"content": [_text(result)]}
        if name == "get_reference":
            ids = list(args.get("ids") or []) + ([args["id"]] if args.get("id") else [])
            if not ids:
                return {"content": [_text("Give an `id` or `ids`.")], "isError": True}
            records, images, problems = get_references(
                library, ids, include_image=args.get("include_image", True) is not False,
                max_size=args.get("max_size") or 1024, include_private=bool(args.get("include_private")),
            )
            body: Dict[str, Any] = {"references": records}
            if problems:
                body["problems"] = problems
            content = [_text(body)]
            for ref_id, data in images:
                content.append(_text(f"Image {ref_id}:"))
                content.append({"type": "image", "data": base64.b64encode(data).decode("ascii"), "mimeType": "image/jpeg"})
            return {"content": content, "isError": not records}
        if name == "library_overview":
            return {"content": [_text(overview(library))]}
    except SearchError as error:
        return {"content": [_text(str(error))], "isError": True}
    raise KeyError(name)


def handle(library: Library, message: dict) -> Optional[dict]:
    method = message.get("method")
    msg_id = message.get("id")
    if msg_id is None:
        return None  # notifications need no answer
    params = message.get("params") or {}
    try:
        if method == "initialize":
            requested = params.get("protocolVersion")
            version = requested if isinstance(requested, str) and re.fullmatch(r"\d{4}-\d{2}-\d{2}", requested) else "2025-06-18"
            result: Any = {
                "protocolVersion": version,
                "capabilities": {"tools": {"listChanged": False}},
                "serverInfo": {"name": "refshot", "title": "Refshot references", "version": VERSION},
                "instructions": INSTRUCTIONS,
            }
        elif method == "ping":
            result = {}
        elif method == "tools/list":
            result = {"tools": TOOLS}
        elif method == "tools/call":
            name = params.get("name")
            if name not in {tool["name"] for tool in TOOLS}:
                return {"jsonrpc": "2.0", "id": msg_id, "error": {"code": -32602, "message": f"Unknown tool: {name}"}}
            result = call_tool(library, name, params.get("arguments") or {})
        elif method in ("resources/list", "prompts/list"):
            result = {method.split("/")[0]: []}
        else:
            return {"jsonrpc": "2.0", "id": msg_id, "error": {"code": -32601, "message": f"Method not found: {method}"}}
    except Exception as error:  # keep the server alive; report instead
        print(f"refshot-mcp: {method} failed: {error!r}", file=sys.stderr)
        return {"jsonrpc": "2.0", "id": msg_id, "error": {"code": -32603, "message": str(error)}}
    return {"jsonrpc": "2.0", "id": msg_id, "result": result}


def serve(library: Library) -> None:
    sys.stdin.reconfigure(encoding="utf-8")
    sys.stdout.reconfigure(encoding="utf-8")
    while True:
        line = sys.stdin.readline()
        if not line:
            break
        if not line.strip():
            continue
        try:
            message = json.loads(line)
        except ValueError:
            reply: Any = {"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "Parse error"}}
        else:
            if isinstance(message, list):
                reply = [r for r in (handle(library, m) for m in message if isinstance(m, dict)) if r] or None
            else:
                reply = handle(library, message) if isinstance(message, dict) else None
        if reply:
            sys.stdout.write(json.dumps(reply, ensure_ascii=False) + "\n")
            sys.stdout.flush()


# MARK: CLI


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Search the Refshot reference library. With no command, runs the MCP server on stdio.")
    parser.add_argument("--library", help="Library folder (default: $REFSHOT_LIBRARY, Refshot's setting, ~/References).")
    commands = parser.add_subparsers(dest="command")
    find = commands.add_parser("search", help="Search references.")
    find.add_argument("query", nargs="*")
    find.add_argument("--type", action="append", dest="types")
    find.add_argument("--color")
    find.add_argument("--since")
    find.add_argument("--limit", type=int, default=10)
    find.add_argument("--private", action="store_true")
    get = commands.add_parser("get", help="Show one reference.")
    get.add_argument("id")
    get.add_argument("--private", action="store_true")
    commands.add_parser("overview", help="Summarise the library.")
    args = parser.parse_args(argv)

    library = Library(Path(args.library) if args.library else library_root())
    if args.command is None:
        serve(library)
        return 0
    try:
        if args.command == "search":
            result: Any = search(library, " ".join(args.query), types=args.types, color=args.color,
                                 limit=args.limit, include_private=args.private, since=args.since)
        elif args.command == "get":
            records, _, problems = get_references(library, [args.id], include_private=args.private)
            result = records[0] if records else {"problems": problems}
        else:
            result = overview(library)
    except SearchError as error:
        print(error, file=sys.stderr)
        return 2
    print(json.dumps(result, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
