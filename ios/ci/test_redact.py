"""Tests of the filter between the signing tools and the log, which anybody can read."""

import subprocess
import sys
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "redact.py"


def redact(text):
    result = subprocess.run(
        [sys.executable, str(SCRIPT)], input=text.encode(), capture_output=True, check=True)
    return result.stdout.decode().replace("\r\n", "\n")


class RedactTests(unittest.TestCase):
    def test_the_name_in_a_signing_identity(self):
        out = redact('    Signing Identity:     "Apple Distribution: Alex Example (ABCDE12345)"\n')
        self.assertNotIn("Alex", out)
        self.assertNotIn("ABCDE12345", out)
        self.assertIn("Apple Distribution: [redacted]", out)

    def test_a_development_identity_without_quotes(self):
        out = redact("Authority=Apple Development: Sam Example (ABCDE12345)\n")
        self.assertNotIn("Sam", out)

    def test_an_address(self):
        out = redact("No account for sam@example.com found\n")
        self.assertNotIn("sam@example.com", out)
        self.assertIn("No account for", out)

    def test_other_lines_stay(self):
        text = "error: No profiles for 'app.ccysoft.mainfo' were found\n** ARCHIVE FAILED **\n"
        self.assertEqual(redact(text), text)

    def test_a_scaled_image_is_not_an_address(self):
        text = "CopyPNGFile AppIcon60x60@2x.png\n"
        self.assertEqual(redact(text), text)


if __name__ == "__main__":
    unittest.main()
