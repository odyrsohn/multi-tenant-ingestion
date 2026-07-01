import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from redaction import StreamingRedactor
from storage import LocalCommitter, object_key
from worker import process_record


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
