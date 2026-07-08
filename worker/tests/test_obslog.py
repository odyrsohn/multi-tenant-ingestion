import json
import logging
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import io
import unittest

import obslog


class TestJsonFormatter(unittest.TestCase):
    def setUp(self):
        self.buf = io.StringIO()
        self.handler = logging.StreamHandler(self.buf)
        self.handler.setFormatter(obslog.JsonFormatter("test-service"))
        self.logger = logging.getLogger("test-obslog")
        self.logger.handlers = [self.handler]
        self.logger.setLevel(logging.DEBUG)
        self.logger.propagate = False

    def line(self) -> dict:
        return json.loads(self.buf.getvalue().strip().splitlines()[-1])

    def test_envelope_base_fields(self):
        obslog.log_event(self.logger, "thing_happened", tenant_id="acme")
        rec = self.line()
        self.assertEqual(rec["msg"], "thing_happened")
        self.assertEqual(rec["service"], "test-service")
        self.assertEqual(rec["tenant_id"], "acme")
        self.assertIn("level", rec)
        self.assertIn("time", rec)

    def test_slice_dimensions_pass_through(self):
        obslog.log_event(
            self.logger,
            "record_redacted",
            tenant_id="acme",
            lang="es",
            client_platform="aaos",
            serving_model="claude-sonnet-5",
            hits=3,
        )
        rec = self.line()
        self.assertEqual(rec["lang"], "es")
        self.assertEqual(rec["client_platform"], "aaos")
        self.assertEqual(rec["serving_model"], "claude-sonnet-5")
        self.assertEqual(rec["hits"], 3)

    def test_level_override(self):
        obslog.log_event(
            self.logger,
            "record_unprocessable",
            level=logging.ERROR,
            failure_mode="poison_message",
        )
        rec = self.line()
        self.assertEqual(rec["level"], "ERROR")
        self.assertEqual(rec["failure_mode"], "poison_message")

    def test_no_prompt_or_response_leak_by_convention(self):
        # obslog itself doesn't filter content — this documents the caller
        # contract: never pass prompt/response as envelope fields.
        obslog.log_event(self.logger, "record_redacted", tenant_id="acme")
        rec = self.line()
        self.assertNotIn("prompt", rec)
        self.assertNotIn("response", rec)


if __name__ == "__main__":
    unittest.main()
