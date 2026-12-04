import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import build_web


class OfflineReleaseTest(unittest.TestCase):
    def test_changing_a_bundled_font_changes_the_immutable_url(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(build_web, "OUT", tmp):
            root = Path(tmp)
            (root / "main.dart.js").write_bytes(b"unchanged")
            assets = root / "assets"
            assets.mkdir()
            face = assets / "regular.ttf"
            face.write_bytes(b"first face")
            first = build_web.version_of()
            (root / "index.html").write_text("fresh bootstrap")
            self.assertEqual(first, build_web.version_of())
            face.write_bytes(b"replacement face")
            self.assertNotEqual(first, build_web.version_of())

    def test_packaging_requires_local_regular_and_bold_fallback_faces(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(build_web, "OUT", tmp):
            assets = Path(tmp, "assets")
            assets.mkdir()
            faces = [{"asset": "regular.ttf"}, {"asset": "bold.ttf", "weight": 700}]
            (assets / "FontManifest.json").write_text(json.dumps([{"family": "Roboto", "fonts": faces}]))
            (assets / "regular.ttf").touch()
            with self.assertRaises(SystemExit):
                build_web.validate_fallback_font()
            (assets / "bold.ttf").touch()
            build_web.validate_fallback_font()

    def test_explicit_release_uses_the_deployment_font_origin(self):
        self.assertEqual(build_web.api_base(["--release"]), build_web.api_base([]))


if __name__ == "__main__":
    unittest.main()
