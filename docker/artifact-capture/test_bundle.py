import io
import json
import unittest

from bundle import MAX_BYTES, read_bundle


def build(*assets):
    return {
        "ok": True,
        "toolchain": "0123456789abcdef",
        "entry": "index.html",
        "files": [
            {"path": "index.html", "content": "<html><head></head></html>"},
            {"path": "index.js", "content": "render()"},
            {"path": "index.css", "content": ""},
            *assets,
        ],
    }


def parse(doc):
    return read_bundle(io.BytesIO(json.dumps(doc).encode()))


class BundleTest(unittest.TestCase):
    def test_reads_text_and_binary_without_extraction(self):
        files = parse(
            build(
                {"path": "assets/icons/hello world.svg", "content": "ü"},
                {"path": "assets/mark.png", "encoding": "base64", "content": "AP8="},
            )
        )
        self.assertEqual(files["assets/icons/hello world.svg"], "ü".encode())
        self.assertEqual(files["assets/mark.png"], b"\x00\xff")

    def test_requires_a_complete_build(self):
        for change in (
            {"ok": False},
            {"ok": 1},
            {"entry": "main.html"},
            {"toolchain": ""},
        ):
            with self.subTest(change=change), self.assertRaises(ValueError):
                parse({**build(), **change})
        for i in range(3):
            doc = build({"path": "assets/x", "content": "x"})
            del doc["files"][i]
            with self.subTest(missing=i), self.assertRaises(ValueError):
                parse(doc)

    def test_rejects_ambiguous_names_and_encodings(self):
        paths = [
            "index.js",
            "/index.js",
            "other.js",
            "assets/",
            "assets/./a",
            "assets/../x",
            "assets/sub//x",
            "assets/a\\b",
            "assets/%2f",
            "assets/a#b",
            "assets/a?b",
            "assets/\0",
            "assets/" + "ü" * 253,
        ]
        for path in paths:
            with self.subTest(path=path), self.assertRaises(ValueError):
                parse(build({"path": path, "content": "x"}))
        with self.assertRaises(ValueError):
            read_bundle(
                io.BytesIO(
                    json.dumps(build())
                    .replace('"ok": true', '"ok": false, "ok": true')
                    .encode()
                )
            )
        for encoding, value in (
            ("binary", "AA=="),
            ("base64", "!"),
            ("base64", "AB=="),
        ):
            with self.subTest(value=value), self.assertRaises(ValueError):
                parse(
                    build({"path": "assets/x", "encoding": encoding, "content": value})
                )

    def test_bounds_the_file_table_and_input(self):
        assets = [{"path": f"assets/{i}", "content": ""} for i in range(254)]
        self.assertEqual(len(parse(build(*assets[:-1]))), 256)
        with self.assertRaises(ValueError):
            parse(build(*assets))
        data = json.dumps(build()).encode().ljust(MAX_BYTES)
        read_bundle(io.BytesIO(data))
        with self.assertRaises(ValueError):
            read_bundle(io.BytesIO(data + b" "))
