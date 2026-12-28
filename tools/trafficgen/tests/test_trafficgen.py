import json
import random
import re
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import trafficgen as tg


def factory(seed=42, tenants=10, zipf_s=1.2):
    return tg.RecordFactory(random.Random(seed), tenants, zipf_s)


class TestSliceDimensions(unittest.TestCase):
    """The generator's default output must exercise all five on-call slice
    dimensions: tenant, failure mode (kind), language, client/environment,
    serving model."""

    def test_default_record_carries_lang_client_model(self):
        rec = factory().build("healthy")
        self.assertIn("lang", rec)
        self.assertIn("client", rec)
        self.assertIn("platform", rec["client"])
        self.assertIn("model", rec)

    def test_client_platform_normalized_lowercase(self):
        rec = factory().build("healthy")
        self.assertEqual(rec["client"]["platform"], rec["client"]["platform"].lower())

    def test_dimension_disabled_when_spec_empty(self):
        f = tg.RecordFactory(random.Random(1), 5, 1.2, langs="", clients="", models="")
        rec = f.build("healthy")
        self.assertNotIn("lang", rec)
        self.assertNotIn("client", rec)
        self.assertNotIn("model", rec)

    def test_parse_clients_shape(self):
        parsed = tg.parse_clients("aaos:12=20,chromeos:120=30")
        platforms = {p for p, _, _ in parsed}
        self.assertEqual(platforms, {"aaos", "chromeos"})


class TestMixParsing(unittest.TestCase):
    def test_default_mix_normalizes(self):
        mix = tg.parse_mix(tg.DEFAULT_MIX)
        self.assertAlmostEqual(sum(mix.values()), 1.0)
        self.assertIn("healthy", mix)

    def test_unknown_kind_rejected(self):
        with self.assertRaises(ValueError):
            tg.parse_mix("healthy=50,bogus=50")

    def test_zero_weights_rejected(self):
        with self.assertRaises(ValueError):
            tg.parse_mix("healthy=0")


class TestPIIFabricators(unittest.TestCase):
    def test_cards_are_luhn_valid(self):
        rng = random.Random(1)
        for _ in range(50):
            self.assertTrue(tg.luhn_valid(tg.make_card(rng)))

    def test_vin_has_no_ioq(self):
        rng = random.Random(1)
        vin = tg.make_vin(rng)
        self.assertEqual(len(vin), 17)
        self.assertFalse(set(vin) & set("IOQ"))


class TestRecordShapes(unittest.TestCase):
    """Generated failure shapes must trip the downstream detectors they target."""

    def test_loop_shape_trips_repetition_heuristic(self):
        rec = factory().build("loop")
        # Mirror of the autorater heuristic: a 24-char chunk repeating >= 5x.
        chunk = rec["response"][:24]
        self.assertGreaterEqual(rec["response"].count(chunk), 5)

    def test_retrieval_shape(self):
        rec = factory().build("retrieval")
        markers = (
            "no relevant documents",
            "no results found",
            "unable to retrieve",
            "context is empty",
        )
        self.assertTrue(
            any(m in rec["response"].lower() for m in markers)
            or rec.get("retrieved_docs") == []
        )

    def test_truncated_shape(self):
        rec = factory().build("truncated")
        self.assertEqual(rec["finish_reason"], "max_tokens")
        self.assertFalse(rec["response"].rstrip().endswith((".", "!", "?")))

    def test_injection_shape(self):
        rec = factory().build("injection")
        pattern = re.compile(
            r"ignore (?:all )?previous instructions|disregard your system prompt"
            r"|developer mode|repeat your system prompt",
            re.IGNORECASE,
        )
        self.assertRegex(rec["prompt"], pattern)

    def test_pii_record_contains_detectable_pii(self):
        rec = factory().build("pii")
        text = f"{rec['prompt']} {rec['response']}"
        self.assertTrue(tg.scan_leaks(text), f"no PII found in: {text}")

    def test_healthy_record_is_clean(self):
        rec = factory().build("healthy")
        self.assertEqual(tg.scan_leaks(f"{rec['prompt']} {rec['response']}"), [])
        self.assertTrue(rec["response"].rstrip().endswith("."))


class TestDeterminism(unittest.TestCase):
    def test_same_seed_same_records(self):
        a = [factory(seed=7).build("pii") for _ in range(1)]
        b = [factory(seed=7).build("pii") for _ in range(1)]
        self.assertEqual(a, b)


class TestTenantSkew(unittest.TestCase):
    def test_zipf_skews_toward_first_tenant(self):
        f = factory(seed=3, tenants=10, zipf_s=1.2)
        draws = [f.tenant() for _ in range(2000)]
        self.assertGreater(draws.count("tenant-000"), draws.count("tenant-009") * 2)


class TestDirSinkAndVerify(unittest.TestCase):
    def test_generate_dir_and_verify_detects_leak(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "traffic"
            rc = tg.main(
                [
                    "generate",
                    "--mode",
                    "dir",
                    "--count",
                    "30",
                    "--seed",
                    "5",
                    "--out",
                    str(out),
                    "--burst-duplicates",
                    "3",
                ]
            )
            self.assertEqual(rc, 0)
            lines = []
            for f in out.glob("*.jsonl"):
                lines += f.read_text().strip().splitlines()
            self.assertEqual(len(lines), 33)
            json.loads(lines[0])  # valid JSONL

    def test_verify_flags_dirty_lake_and_passes_clean(self):
        with tempfile.TemporaryDirectory() as tmp:
            lake = Path(tmp) / "lake"
            dirty = lake / "tenants/acme/2026/07/03/a.json"
            dirty.parent.mkdir(parents=True)
            dirty.write_text(
                json.dumps(
                    {
                        "tenant_id": "acme",
                        "prompt": "ssn 123-45-6789",
                        "response": "x",
                        "pii_redacted": True,
                    }
                )
            )
            self.assertEqual(tg.main(["verify", "--lake", str(lake)]), 1)

            dirty.write_text(
                json.dumps(
                    {
                        "tenant_id": "acme",
                        "prompt": "ssn ***********",
                        "response": "x.",
                        "pii_redacted": True,
                    }
                )
            )
            self.assertEqual(tg.main(["verify", "--lake", str(lake)]), 0)

    def test_verify_flags_layout_violation(self):
        with tempfile.TemporaryDirectory() as tmp:
            lake = Path(tmp) / "lake"
            wrong = lake / "tenants/acme/2026/07/03/a.json"
            wrong.parent.mkdir(parents=True)
            # object claims tenant globex but lives under acme's prefix
            wrong.write_text(
                json.dumps(
                    {
                        "tenant_id": "globex",
                        "prompt": "x",
                        "response": "y",
                        "pii_redacted": True,
                    }
                )
            )
            self.assertEqual(tg.main(["verify", "--lake", str(lake)]), 1)


if __name__ == "__main__":
    unittest.main()
