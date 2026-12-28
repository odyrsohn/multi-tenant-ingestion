"""Azure adapter tests — fake clients only, no Azure SDK required
(the SDKs are lazily imported inside the real constructors; these tests
inject fakes, mirroring the boto3/FakeS3Client pattern)."""

import json
import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import storage
import worker
from redaction import StreamingRedactor


class FakeContainerClient:
    def __init__(self):
        self.uploads = []

    def upload_blob(self, name, data, overwrite, content_type):
        self.uploads.append({"name": name, "data": data, "overwrite": overwrite})


class TestBlobCommitter(unittest.TestCase):
    def test_commit_lands_under_tenant_prefix(self):
        client = FakeContainerClient()
        committer = storage.BlobCommitter(
            "https://acct.blob.core.windows.net", "data-lake", container_client=client
        )

        key = committer.commit("acme", {"record_id": "r1", "x": 1})

        self.assertTrue(key.startswith("tenants/acme/"))
        self.assertEqual(len(client.uploads), 1)
        self.assertEqual(client.uploads[0]["name"], key)
        self.assertEqual(
            json.loads(client.uploads[0]["data"]), {"record_id": "r1", "x": 1}
        )

    def test_path_traversal_rejected_same_as_s3(self):
        committer = storage.BlobCommitter(
            "https://x", "c", container_client=FakeContainerClient()
        )
        with self.assertRaises(ValueError):
            committer.commit("a/b", {})


class TestCommitterSelection(unittest.TestCase):
    def test_azure_provider_selects_blob(self):
        env = {
            "CLOUD_PROVIDER": "azure",
            "BLOB_ACCOUNT_URL": "https://acct.blob.core.windows.net",
            "BLOB_CONTAINER": "data-lake",
        }
        with (
            mock.patch.dict("os.environ", env, clear=False),
            mock.patch.object(storage, "BlobCommitter") as blob_cls,
        ):
            storage.committer_from_env()
        blob_cls.assert_called_once_with(
            "https://acct.blob.core.windows.net", "data-lake"
        )

    def test_aws_provider_selects_s3(self):
        env = {"CLOUD_PROVIDER": "aws", "DATA_LAKE_BUCKET": "lake"}
        with (
            mock.patch.dict("os.environ", env, clear=False),
            mock.patch.object(storage, "S3Committer") as s3_cls,
        ):
            storage.committer_from_env()
        s3_cls.assert_called_once_with("lake")

    def test_unknown_provider_rejected(self):
        with (
            mock.patch.dict("os.environ", {"CLOUD_PROVIDER": "gcp"}, clear=False),
            self.assertRaises(ValueError),
        ):
            storage.committer_from_env()

    def test_unset_provider_keeps_local_fallback(self):
        import os

        cleaned = {
            k: os.environ.pop(k, None) for k in ("CLOUD_PROVIDER", "DATA_LAKE_BUCKET")
        }
        try:
            committer = storage.committer_from_env()
        finally:
            for k, v in cleaned.items():
                if v is not None:
                    os.environ[k] = v
        self.assertIsInstance(committer, storage.LocalCommitter)


class FakeSBMessage:
    def __init__(self, body: bytes, message_id="m1"):
        self.body = [body]  # the SDK yields body sections
        self.message_id = message_id


class FakeSBReceiver:
    def __init__(self):
        self.completed = []
        self.dead_lettered = []

    def complete_message(self, msg):
        self.completed.append(msg)

    def dead_letter_message(self, msg, reason, error_description):
        self.dead_lettered.append((msg, reason))


class TestServiceBusHandling(unittest.TestCase):
    def test_good_message_committed_and_completed(self):
        receiver = FakeSBReceiver()
        client = FakeContainerClient()
        committer = storage.BlobCommitter("https://x", "c", container_client=client)
        msg = FakeSBMessage(
            json.dumps(
                {"tenant_id": "acme", "prompt": "ssn 123-45-6789", "response": "ok"}
            ).encode()
        )

        ok = worker.handle_servicebus_message(
            msg, receiver, StreamingRedactor(), committer
        )

        self.assertTrue(ok)
        self.assertEqual(len(receiver.completed), 1)
        self.assertEqual(receiver.dead_lettered, [])
        self.assertEqual(len(client.uploads), 1)
        # Redaction happened before commit.
        self.assertNotIn(b"123-45-6789", client.uploads[0]["data"])

    def test_poison_message_dead_lettered_explicitly(self):
        receiver = FakeSBReceiver()
        committer = storage.BlobCommitter(
            "https://x", "c", container_client=FakeContainerClient()
        )
        msg = FakeSBMessage(b'{"prompt": "no tenant_id"}')

        ok = worker.handle_servicebus_message(
            msg, receiver, StreamingRedactor(), committer
        )

        self.assertFalse(ok)
        self.assertEqual(receiver.completed, [])
        self.assertEqual(len(receiver.dead_lettered), 1)
        self.assertEqual(receiver.dead_lettered[0][1], "poison_message")


if __name__ == "__main__":
    unittest.main()
