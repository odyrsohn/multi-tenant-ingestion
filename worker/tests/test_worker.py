import io
import json
import logging
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import obslog
from redaction import StreamingRedactor
from storage import LocalCommitter, object_key
from worker import process_record


def capture_logger():
    """Attach a JSON-capturing handler to the module logger obslog.configure
    would normally install on the root logger."""
    buf = io.StringIO()
    handler = logging.StreamHandler(buf)
    handler.setFormatter(obslog.JsonFormatter("redaction-worker"))
    logging.getLogger().handlers = [handler]
    logging.getLogger().setLevel(logging.INFO)
    return buf


def parsed_lines(buf: io.StringIO) -> list[dict]:
    return [json.loads(line) for line in buf.getvalue().strip().splitlines() if line]


class TestProcessRecord(unittest.TestCase):
    def test_redacts_both_fields(self):
        record = {
            "tenant_id": "acme",
            "prompt": "my email is a@b.co",
            "response": "noted: a@b.co and ssn 123-45-6789",
        }
        clean = process_record(record, StreamingRedactor())
        self.assertNotIn("a@b.co", clean["prompt"])
        self.assertNotIn("123-45-6789", clean["response"])
        self.assertTrue(clean["pii_redacted"])
        # Original record must not be mutated.
        self.assertIn("a@b.co", record["prompt"])

    def test_redaction_emits_structured_event_with_slice_dims(self):
        buf = capture_logger()
        record = {
            "tenant_id": "acme",
            "record_id": "r1",
            "lang": "es",
            "model": "claude-sonnet-5",
            "client": {"platform": "aaos", "os_version": "12"},
            "prompt": "my email is a@b.co",
            "response": "noted",
        }
        process_record(record, StreamingRedactor())

        events = [r for r in parsed_lines(buf) if r["msg"] == "record_redacted"]
        self.assertEqual(len(events), 1)
        ev = events[0]
        self.assertEqual(ev["tenant_id"], "acme")
        self.assertEqual(ev["lang"], "es")
        self.assertEqual(ev["client_platform"], "aaos")
        self.assertEqual(ev["serving_model"], "claude-sonnet-5")
        self.assertEqual(ev["hits_by_kind"], {"email": 1})
        # Content never leaks into the envelope.
        self.assertNotIn("prompt", ev)
        self.assertNotIn("response", ev)

    def test_no_redaction_event_when_clean(self):
        buf = capture_logger()
        process_record(
            {"tenant_id": "acme", "prompt": "hello", "response": "hi"},
            StreamingRedactor(),
        )
        events = [r for r in parsed_lines(buf) if r["msg"] == "record_redacted"]
        self.assertEqual(events, [])


class TestTenantIsolation(unittest.TestCase):
    def test_key_is_tenant_prefixed(self):
        key = object_key("acme", "r1")
        self.assertTrue(key.startswith("tenants/acme/"))

    def test_path_traversal_rejected(self):
        for bad in ("", "a/b", ".."):
            with self.assertRaises(ValueError):
                object_key(bad)

    def test_local_commit_lands_under_tenant_prefix(self):
        import tempfile

        with tempfile.TemporaryDirectory() as tmp:
            path = LocalCommitter(tmp).commit("acme", {"record_id": "r1", "x": 1})
            self.assertIn("tenants/acme/", path)
            self.assertTrue(Path(path).exists())


if __name__ == "__main__":
    unittest.main()
