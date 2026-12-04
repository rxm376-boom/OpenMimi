import unittest
from deploy import host


class OriginTests(unittest.TestCase):
    def test_custom_host(self):
        self.assertEqual(host("https://events.example.org"), "events.example.org")

    def test_origins_cannot_contain_credentials_paths_or_build_directives(self):
        for value in ("http://example.org", "https://name@example.org", "https://example.org/a",
                      "https://example.org\nRUN invalid", "https://example.org?query=x"):
            with self.subTest(value=value), self.assertRaises(ValueError):
                host(value)
