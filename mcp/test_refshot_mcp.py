"""Tests for refshot_mcp against a temporary library shaped like the one Refshot writes.

Run: /usr/bin/python3 -m unittest discover -s mcp   (from the refshot folder)
"""

import base64
import json
import os
import plistlib
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
import zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import refshot_mcp as rm  # noqa: E402

SERVER = Path(__file__).resolve().parent / "refshot_mcp.py"


def png(rgb, size=8):
    raw = b"".join(b"\x00" + bytes(rgb) * size for _ in range(size))

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)

    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))


def record(ref_id, file, palette, classification=None, private=False, app="Safari", window="Some page"):
    """The fields Swift's JSONEncoder writes for a RefRecord; nil optionals are left out, as Swift does."""
    day, time = ref_id.split("_")
    out = {
        "createdAt": f"{day}T{time[:2]}:{time[2:4]}:{time[4:]}Z",
        "file": file,
        "id": ref_id,
        "isPrivate": private,
        "mode": "private" if private else "both",
        "palette": [{"hex": h, "share": s} for h, s in palette],
        "pixelHeight": 900,
        "pixelWidth": 1440,
        "source": {"app": app, "bundleID": "com.example." + app.lower(), "windowTitle": window},
    }
    if classification:
        out["classification"] = classification
        out["model"] = "claude-haiku-5-5"
    return out


def classification(title, types, style, mood, subject="", note="", tags=()):
    return {"title": title, "types": types, "style": style, "mood": mood, "subject": subject,
            "note": note, "tags": list(tags)}


A = record("2026-10-01_101500", "2026-10/2026-10-01_101500_pastel-editorial-spot-illustration.png",
           [("#F6C29A", 0.41), ("#FBF6EE", 0.38), ("#2E2E2E", 0.05)],
           classification("pastel editorial spot illustration", ["Illustration"], ["pastel", "editorial", "soft grain"],
                          "calm, airy", "a woman reading under a lamp", "Peach and cream with one dark accent.",
                          ["magazine", "spot art"]))
B = record("2026-10-05_120000", "2026-10/2026-10-05_120000_pastel-pricing-cards.png",
           [("#FFFFFF", 0.6), ("#C8B6E2", 0.2), ("#F2C6C2", 0.1)],
           classification("pastel pricing cards", ["UI element", "Layout"], ["pastel", "soft gradient", "rounded cards"],
                          "friendly", "three pricing tiers", "Soft tier cards.", ["pricing", "saas"]))
C = record("2026-10-10_090000", "2026-10/2026-10-10_090000_dense-dark-dashboard.png",
           [("#111318", 0.7), ("#3B82F6", 0.1), ("#22C55E", 0.05)],
           classification("dense dark dashboard", ["Data viz", "UI element"], ["dense dashboard", "dark mode", "monospace"],
                          "technical", "analytics charts", "Tight grid of charts.", ["charts", "grafana"]),
           app="Arc")
D = record("2026-10-12_150000", "2026-10/2026-10-12_150000_editorial-serif-headline.png",
           [("#FFFFFF", 0.8), ("#111111", 0.15)],
           classification("editorial serif headline", ["Typography"], ["editorial serif", "high contrast"],
                          "confident", "a magazine headline", "Huge serif with tight tracking.", ["kávéház", "headline"]))
E = record("2026-10-14_080000", "2026-10/2026-10-14_080000.png", [("#F6C29A", 0.5), ("#FFFFFF", 0.5)],
           private=True, app="Mail", window="Private thing")
F = record("2026-10-15_110000", "2026-10/2026-10-15_110000_isometric-warehouse-illustration.png",
           [("#E8DCC4", 0.5), ("#6D4C41", 0.2)],
           classification("isometric warehouse illustration", ["Illustration"], ["flat isometric", "muted"],
                          "orderly", "a warehouse", "Clean isometric shelves.", ["logistics"]))
F_OLD = dict(F, classification=classification("old title", ["Other"], ["draft"], "none"))
G = record("2026-10-16_100000", "2026-10/2026-10-16_100000_gone.png", [("#FF0000", 1.0)],
           classification("deleted pastel thing", ["Illustration"], ["pastel"], "gone"))
H_INDEX = record("2026-10-02_090000", "2026-10/2026-10-02_090000_poster.png", [("#E94F37", 0.5), ("#F5EEDC", 0.5)],
                 classification("poster", ["Illustration"], ["old"], "old"))
H_EDITED = dict(H_INDEX, classification=classification("hand edited riso poster", ["Illustration"], ["risograph"], "punchy"))


def build_library(root: Path):
    month = root / "2026-10"
    favorites = root / "favorites"
    month.mkdir(parents=True)
    favorites.mkdir()

    def save(rec, folder=None, sidecar=True, image=True, color=(200, 200, 200)):
        image_path = (folder or root) / rec["file"] if folder is None else folder / Path(rec["file"]).name
        if image:
            image_path.write_bytes(png(color))
        if sidecar:
            image_path.with_suffix(".json").write_text(json.dumps(rec, indent=2, sort_keys=True))

    save(A, color=(246, 194, 154))
    save(B)
    save(C)
    save(D)
    save(E)
    save(F, sidecar=False)                    # only in index.jsonl
    save(G, image=False)                      # image deleted
    save(H_EDITED, folder=favorites)          # moved by hand and re-described
    lines = [dict(A, classification=classification("draft", ["Other"], [], "")), A, B, C, D, E, F_OLD, F, G, H_INDEX]
    (root / "index.jsonl").write_text("".join(json.dumps(r, sort_keys=True) + "\n" for r in lines))
    (root / "README.md").write_text("# References\n")
    (root / "notes.json").write_text('{"not": "a record"}')


class Fixture(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory()
        cls.root = Path(cls.temp.name) / "References"
        build_library(cls.root)
        cls.cache = Path(cls.temp.name) / "cache"
        cls.library = rm.Library(cls.root, cache_dir=cls.cache)

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    def ids(self, result):
        return [r["id"] for r in result["results"]]


class ColorMath(unittest.TestCase):
    def test_srgb_to_lab(self):
        for rgb, expected in [((255, 255, 255), (100.0, 0.0, 0.0)), ((255, 0, 0), (53.2408, 80.0925, 67.2032)),
                              ((0, 0, 0), (0.0, 0.0, 0.0))]:
            for got, want in zip(rm.srgb_to_lab(rgb), expected):
                self.assertAlmostEqual(got, want, places=2)

    def test_ciede2000_matches_sharma_reference_pairs(self):
        pairs = [
            ((50.0000, 2.6772, -79.7751), (50.0000, 0.0000, -82.7485), 2.0425),
            ((50.0000, 0.0000, 0.0000), (50.0000, -1.0000, 2.0000), 2.3669),
            ((50.0000, 2.4900, -0.0010), (50.0000, -2.4900, 0.0009), 7.1792),
            ((50.0000, 2.4900, -0.0010), (50.0000, -2.4900, 0.0011), 7.2195),
            ((50.0000, -0.0010, 2.4900), (50.0000, 0.0009, -2.4900), 4.8045),
            ((50.0000, 2.5000, 0.0000), (50.0000, 0.0000, -2.5000), 4.3065),
            ((50.0000, 2.5000, 0.0000), (73.0000, 25.0000, -18.0000), 27.1492),
            ((50.0000, 2.5000, 0.0000), (56.0000, -27.0000, -3.0000), 31.9030),
            ((60.2574, -34.0099, 36.2677), (60.4626, -34.1751, 39.4387), 1.2644),
            ((6.7747, -0.2908, -2.4247), (5.8714, -0.0985, -2.2286), 0.6377),
            ((2.0776, 0.0795, -1.1350), (0.9033, -0.0636, -0.5514), 0.9082),
        ]
        for lab1, lab2, expected in pairs:
            self.assertAlmostEqual(rm.ciede2000(lab1, lab2), expected, places=4, msg=(lab1, lab2))
            self.assertAlmostEqual(rm.ciede2000(lab2, lab1), expected, places=4, msg="symmetry")

    def test_parse_color(self):
        self.assertEqual(rm.parse_color("#fc9")[0], "#FFCC99")
        self.assertEqual(rm.parse_color("f6c29a")[1], (246, 194, 154))
        self.assertEqual(rm.parse_color("Peach")[0], "peach")
        self.assertIsNone(rm.parse_color("not a color"))


class Loading(Fixture):
    def test_reads_index_and_sidecars_skipping_missing_and_private(self):
        ids = {r.id for r in self.library.refs()}
        self.assertEqual(ids, {A["id"], B["id"], C["id"], D["id"], F["id"], H_INDEX["id"]})
        self.assertIn(E["id"], {r.id for r in self.library.refs(include_private=True)})

    def test_index_only_record_uses_its_last_line(self):
        ref, _ = self.library.find(F["id"])
        self.assertEqual(ref.classification["title"], "isometric warehouse illustration")
        self.assertIsNone(ref.sidecar)

    def test_sidecar_beats_index_and_follows_a_hand_move(self):
        ref, _ = self.library.find(H_INDEX["id"])
        self.assertEqual(ref.classification["title"], "hand edited riso poster")
        self.assertEqual(ref.image, self.root / "favorites" / "2026-10-02_090000_poster.png")
        result = rm.search(self.library, "risograph")
        self.assertEqual(self.ids(result), [H_INDEX["id"]])
        self.assertTrue(Path(result["results"][0]["image"]).is_file())

    def test_paths_never_leave_the_library(self):
        self.assertIsNone(self.library._image_in_root("../outside.png"))
        self.assertIsNotNone(self.library._image_in_root(A["file"]))

    def test_find_by_file_name(self):
        ref, _ = self.library.find("2026-10-01_101500_pastel-editorial-spot-illustration.png")
        self.assertEqual(ref.id, A["id"])

    def test_preference_root(self):
        folder = Path(self.temp.name)
        plain = folder / "plain.plist"
        plain.write_bytes(plistlib.dumps({"libraryRoot": "~/Design Refs"}))
        self.assertEqual(rm.preference_root(plain), Path.home() / "Design Refs")
        archived = folder / "archived.plist"
        nsurl = plistlib.dumps({
            "$archiver": "NSKeyedArchiver", "$version": 100000, "$top": {"root": plistlib.UID(1)},
            "$objects": ["$null", {"NS.base": plistlib.UID(0), "NS.relative": plistlib.UID(2), "$class": plistlib.UID(3)},
                         "file:///Users/x/My%20Refs/", {"$classname": "NSURL", "$classes": ["NSURL", "NSObject"]}],
        }, fmt=plistlib.FMT_BINARY)
        archived.write_bytes(plistlib.dumps({"libraryRoot": nsurl}))
        self.assertEqual(rm.preference_root(archived), Path("/Users/x/My Refs/"))
        self.assertIsNone(rm.preference_root(folder / "missing.plist"))


class Searching(Fixture):
    def test_full_match_ranks_first_then_partial_matches(self):
        result = rm.search(self.library, "use my references for pastel editorial illustration")
        ids = self.ids(result)
        self.assertEqual(ids[0], A["id"])
        self.assertNotIn("missing", result["results"][0]["match"])
        self.assertEqual(set(ids), {A["id"], B["id"], D["id"], F["id"], H_INDEX["id"]})
        self.assertNotIn(C["id"], ids)
        self.assertEqual(result["results"][0]["image"], str(self.root / A["file"]))

    def test_partial_word_matches(self):
        self.assertIn(C["id"], self.ids(rm.search(self.library, "dashboards")))
        self.assertIn(F["id"], self.ids(rm.search(self.library, "isometry")))

    def test_accents_fold(self):
        self.assertEqual(self.ids(rm.search(self.library, "kavehaz")), [D["id"]])

    def test_types_filter_and_aliases(self):
        self.assertEqual(set(self.ids(rm.search(self.library, types=["illustration"]))), {A["id"], F["id"], H_INDEX["id"]})
        self.assertEqual(self.ids(rm.search(self.library, types=["chart"])), [C["id"]])
        self.assertEqual(self.ids(rm.search(self.library, "pastel", types=["UI element"])), [B["id"]])
        with self.assertRaises(rm.SearchError):
            rm.search(self.library, types=["spaceship"])

    def test_color_matches_by_perceptual_distance(self):
        result = rm.search(self.library, color="#F4C4A0")  # not the stored hex, but close to A's peach
        self.assertEqual(self.ids(result)[0], A["id"])
        self.assertEqual(result["results"][0]["match"]["color"][0]["swatch"], "#F6C29A")
        self.assertLess(result["results"][0]["match"]["color"][0]["distance"], 3)
        self.assertNotIn(E["id"], self.ids(result))
        self.assertEqual(self.ids(rm.search(self.library, color="#2F6FE0")), [C["id"]])
        self.assertNotIn(A["id"], self.ids(rm.search(self.library, color="#0000FF")))

    def test_several_colors_must_all_appear(self):
        self.assertEqual(self.ids(rm.search(self.library, color="#C8B6E2, #F2C6C2")), [B["id"]])
        self.assertEqual(self.ids(rm.search(self.library, color="#C8B6E2, #3B82F6")), [])

    def test_color_word_in_query_uses_the_palette(self):
        result = rm.search(self.library, "lavender")
        self.assertEqual(self.ids(result), [B["id"]])
        self.assertIn("lavender", result["results"][0]["match"]["color_words"])

    def test_color_and_query_together(self):
        self.assertEqual(self.ids(rm.search(self.library, "pastel", color="peach"))[0], A["id"])

    def test_private_only_on_request(self):
        self.assertNotIn(E["id"], self.ids(rm.search(self.library, "mail")))
        self.assertIn(E["id"], self.ids(rm.search(self.library, color="#F6C29A", include_private=True)))
        ref, problem = self.library.find(E["id"])
        self.assertIsNone(ref)
        self.assertIn("private", problem)
        self.assertIsNotNone(self.library.find(E["id"], include_private=True)[0])

    def test_no_query_lists_newest_first(self):
        self.assertEqual(self.ids(rm.search(self.library)), [F["id"], D["id"], C["id"], B["id"], H_INDEX["id"], A["id"]])
        self.assertEqual(self.ids(rm.search(self.library, limit=2)), [F["id"], D["id"]])

    def test_since(self):
        self.assertEqual(set(self.ids(rm.search(self.library, since="2026-10-10"))), {C["id"], D["id"], F["id"]})

    def test_nothing_found_suggests_vocabulary(self):
        result = rm.search(self.library, "brutalist")
        self.assertEqual(result["results"], [])
        self.assertIn("pastel", result["next"])

    def test_overview(self):
        summary = rm.overview(self.library)
        self.assertEqual(summary["references"], 6)
        self.assertEqual(summary["private_not_shown"], 1)
        self.assertEqual(summary["types"]["Illustration"], 3)
        self.assertEqual(summary["style_words"]["pastel"], 2)


class Tools(Fixture):
    def test_get_reference_with_image(self):
        if not shutil.which("sips"):
            self.skipTest("sips is macOS only")
        result = rm.call_tool(self.library, "get_reference", {"id": A["id"]})
        self.assertFalse(result["isError"])
        images = [c for c in result["content"] if c["type"] == "image"]
        self.assertEqual(len(images), 1)
        self.assertTrue(base64.b64decode(images[0]["data"]).startswith(b"\xff\xd8"))
        body = json.loads(result["content"][0]["text"])
        self.assertEqual(body["references"][0]["title"], "pastel editorial spot illustration")

    def test_get_reference_refuses_private_and_unknown(self):
        result = rm.call_tool(self.library, "get_reference", {"ids": [E["id"], "nope"], "include_image": False})
        self.assertTrue(result["isError"])
        self.assertIn("private", result["content"][0]["text"])

    def test_bad_type_is_a_tool_error(self):
        result = rm.call_tool(self.library, "search_references", {"types": ["spaceship"]})
        self.assertTrue(result["isError"])
        self.assertIn("Illustration", result["content"][0]["text"])


class Protocol(Fixture):
    def converse(self, messages):
        env = dict(os.environ, REFSHOT_LIBRARY=str(self.root))
        process = subprocess.run(
            [sys.executable, str(SERVER)], input="".join(json.dumps(m) + "\n" for m in messages),
            capture_output=True, text=True, env=env, timeout=30,
        )
        self.assertEqual(process.returncode, 0, process.stderr)
        return [json.loads(line) for line in process.stdout.splitlines()]

    def test_stdio_session(self):
        replies = self.converse([
            {"jsonrpc": "2.0", "id": 1, "method": "initialize",
             "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "test", "version": "0"}}},
            {"jsonrpc": "2.0", "method": "notifications/initialized"},
            {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
            {"jsonrpc": "2.0", "id": 3, "method": "tools/call",
             "params": {"name": "search_references", "arguments": {"query": "pastel editorial illustration", "limit": 3}}},
            {"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "nope", "arguments": {}}},
            {"jsonrpc": "2.0", "id": 5, "method": "ping"},
            {"jsonrpc": "2.0", "id": 6, "method": "does/not/exist"},
        ])
        self.assertEqual([r["id"] for r in replies], [1, 2, 3, 4, 5, 6])
        init = replies[0]["result"]
        self.assertEqual(init["protocolVersion"], "2025-06-18")
        self.assertIn("tools", init["capabilities"])
        self.assertIn("my references", init["instructions"])
        self.assertEqual({t["name"] for t in replies[1]["result"]["tools"]},
                         {"search_references", "get_reference", "library_overview"})
        found = json.loads(replies[2]["result"]["content"][0]["text"])
        self.assertEqual(found["results"][0]["id"], A["id"])
        self.assertEqual(found["returned"], 3)
        self.assertEqual(replies[3]["error"]["code"], -32602)
        self.assertEqual(replies[4]["result"], {})
        self.assertEqual(replies[5]["error"]["code"], -32601)

    def test_cli_search(self):
        env = dict(os.environ, REFSHOT_LIBRARY=str(self.root))
        process = subprocess.run([sys.executable, str(SERVER), "search", "dark", "dashboard"],
                                 capture_output=True, text=True, env=env, timeout=30)
        self.assertEqual(process.returncode, 0, process.stderr)
        self.assertEqual(json.loads(process.stdout)["results"][0]["id"], C["id"])


if __name__ == "__main__":
    unittest.main()


class LikedNote(unittest.TestCase):
    """The note typed at capture time ("the donut chart") is searchable and shown."""

    def test_user_note_is_searched_and_returned(self):
        root = Path(tempfile.mkdtemp())
        try:
            (root / "2026-10").mkdir()
            rec = record("2026-10-18_090000", "2026-10/2026-10-18_090000_sales-dashboard.png", [("#1F2937", 0.8)],
                         classification("sales dashboard", ["Data viz"], ["dense dashboard"], "focused"))
            rec["userNote"] = "One element: the donut chart in the corner"
            (root / rec["file"]).write_bytes(png((31, 41, 55)))
            (root / "index.jsonl").write_text(json.dumps(rec) + "\n")
            result = rm.search(rm.Library(root, cache_dir=root / ".cache"), query="donut")
            refs = result.get("references") or result.get("results") or []
            self.assertEqual([r["id"] for r in refs], ["2026-10-18_090000"])
            self.assertEqual(refs[0]["liked"], "One element: the donut chart in the corner")
        finally:
            shutil.rmtree(root)


class Recording(unittest.TestCase):
    """A screen recording is found by 'video' and points at both the mp4 and its contact sheet."""

    def test_video_record_is_searchable_and_described(self):
        root = Path(tempfile.mkdtemp())
        try:
            (root / "2026-10").mkdir()
            rec = record("2026-10-18_120000", "2026-10/2026-10-18_120000_card-stack-transition.png", [("#202020", 0.9)],
                         classification("card stack transition", ["Motion", "UI element"], ["spring easing"], "playful"))
            rec["video"] = "2026-10/2026-10-18_120000_card-stack-transition.mp4"
            rec["durationSeconds"] = 12.4
            (root / rec["file"]).write_bytes(png((32, 32, 32)))
            (root / rec["video"]).write_bytes(b"\x00\x00\x00\x18ftypmp42")
            (root / "index.jsonl").write_text(json.dumps(rec) + "\n")
            result = rm.search(rm.Library(root, cache_dir=root / ".cache"), query="video")
            refs = result.get("references") or result.get("results") or []
            self.assertEqual([r["id"] for r in refs], ["2026-10-18_120000"])
            self.assertTrue(refs[0]["video"].endswith(".mp4"))
            self.assertEqual(refs[0]["duration_seconds"], 12.4)
        finally:
            shutil.rmtree(root)
