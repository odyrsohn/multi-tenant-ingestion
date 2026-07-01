import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from redaction import MAX_PII_SPAN, StreamingRedactor, luhn_valid


class TestRedactInplace(unittest.TestCase):
    def setUp(self):
        self.r = StreamingRedactor()

    def test_email_masked(self):
        buf = bytearray(b"contact driver at jane.doe@example.com today")
        self.r.redact_inplace(buf)
        self.assertNotIn(b"jane.doe@example.com", buf)
        self.assertIn(b"*" * len("jane.doe@example.com"), buf)

    def test_ssn_and_vin_masked(self):
        buf = bytearray(b"ssn 123-45-6789 vin 1HGCM82633A004352 end")
        self.r.redact_inplace(buf)
        self.assertNotIn(b"123-45-6789", buf)
        self.assertNotIn(b"1HGCM82633A004352", buf)

    def test_credit_card_requires_luhn(self):
        valid = bytearray(b"card 4111 1111 1111 1111 ok")
        invalid = bytearray(b"card 4111 1111 1111 1112 ok")
        self.r.redact_inplace(valid)
        self.assertNotIn(b"4111 1111 1111 1111", valid)
        self.assertEqual(self.r.stats.hits.get("credit_card"), 1)
        # Non-Luhn digits must not count as a card (other matchers may still
        # mask them — over-masking digit runs is the safe direction).
        self.r.redact_inplace(invalid)
        self.assertEqual(self.r.stats.hits.get("credit_card"), 1)

    def test_length_preserved(self):
        original = b"ping 10.0.0.1 from telemetry unit"
        buf = bytearray(original)
        self.r.redact_inplace(buf)
        self.assertEqual(len(buf), len(original))

    def test_no_copy(self):
        buf = bytearray(b"email x@y.io here")
        before = id(buf)
        self.r.redact_inplace(buf)
        self.assertEqual(id(buf), before)


class TestLuhn(unittest.TestCase):
    def test_known_values(self):
        self.assertTrue(luhn_valid(b"4111111111111111"))
        self.assertFalse(luhn_valid(b"4111111111111112"))


class TestStreaming(unittest.TestCase):
    def test_boundary_straddling_match(self):
        # Split an email across two chunks; the overlap carry must catch it.
        payload = b"A" * 100 + b" jane.doe@example.com " + b"B" * 100
        chunks = [payload[:110], payload[110:]]
        r = StreamingRedactor(chunk_size=128)
        out = b"".join(r.redact_stream(chunks))
        self.assertEqual(len(out), len(payload))
        self.assertNotIn(b"jane.doe@example.com", out)

    def test_large_stream_constant_output(self):
        line = b"vehicle 5 telemetry speed=88 contact ops@fleet.example.com\n"
        chunks = [line * 200 for _ in range(50)]  # ~600 KB
        r = StreamingRedactor(chunk_size=32 * 1024)
        out = b"".join(r.redact_stream(chunks))
        self.assertEqual(len(out), sum(len(c) for c in chunks))
        self.assertNotIn(b"ops@fleet.example.com", out)
        self.assertEqual(r.stats.hits["email"], 200 * 50)

    def test_chunk_size_must_exceed_overlap(self):
        with self.assertRaises(ValueError):
            StreamingRedactor(chunk_size=MAX_PII_SPAN)


if __name__ == "__main__":
    unittest.main()
