"""Long-term storage committers with strict tenant path isolation.

Every object lands under ``tenants/<tenant_id>/...`` — the same prefix scheme
the Terraform IAM policies enforce, so a worker credential scoped to one
tenant prefix physically cannot write across tenants.
"""

from __future__ import annotations

import json
import logging
import os
import uuid
from datetime import datetime, timezone
from pathlib import Path

import obslog

# Root logger's handler/formatter is installed by obslog.configure() in
# worker.py's entrypoint; this logger just needs a name for propagation.
log = logging.getLogger("redaction-worker.storage")


def object_key(tenant_id: str, record_id: str | None = None) -> str:
    if not tenant_id or "/" in tenant_id or ".." in tenant_id:
        raise ValueError(f"invalid tenant_id: {tenant_id!r}")
    now = datetime.now(timezone.utc)
    rid = record_id or uuid.uuid4().hex
    return f"tenants/{tenant_id}/{now:%Y/%m/%d}/{rid}.json"


class S3Committer:
    """Commits clean records to the multi-tenant S3 data lake."""

    def __init__(self, bucket: str):
        import boto3  # deferred: local mode must not require AWS deps

        self.bucket = bucket
        self.client = boto3.client("s3")

    def commit(self, tenant_id: str, record: dict) -> str:
        key = object_key(tenant_id, record.get("record_id"))
        self.client.put_object(
            Bucket=self.bucket,
            Key=key,
            Body=json.dumps(record).encode("utf-8"),
            ContentType="application/json",
            ServerSideEncryption="aws:kms",
            Tagging=f"tenant_id={tenant_id}",
        )
        return key


class BlobCommitter:
    """Commits clean records to Azure Blob Storage — the Azure translation
    of S3Committer (same tenant-prefixed key scheme; the ABAC role
    conditions in iac/azure/rbac.tf enforce the same isolation).

    `container_client` is injectable for tests; otherwise the Azure SDK is
    imported lazily (exactly the boto3 pattern) and authenticated via
    DefaultAzureCredential (managed identity in Container Apps, `az login`
    locally).
    """

    def __init__(self, account_url: str, container: str, container_client=None):
        self.container = container
        if container_client is not None:
            self.client = container_client
            return
        from azure.identity import DefaultAzureCredential  # deferred
        from azure.storage.blob import BlobServiceClient  # deferred

        service = BlobServiceClient(account_url, credential=DefaultAzureCredential())
        self.client = service.get_container_client(container)

    def commit(self, tenant_id: str, record: dict) -> str:
        key = object_key(tenant_id, record.get("record_id"))
        self.client.upload_blob(
            name=key,
            data=json.dumps(record).encode("utf-8"),
            overwrite=True,
            content_type="application/json",
        )
        return key


class LocalCommitter:
    """Filesystem committer for docker-compose / tests."""

    def __init__(self, root: str = "./data"):
        self.root = Path(root)

    def commit(self, tenant_id: str, record: dict) -> str:
        key = object_key(tenant_id, record.get("record_id"))
        path = self.root / key
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(record, indent=2))
        obslog.log_event(log, "record_committed", tenant_id=tenant_id, path=str(path))
        return str(path)


def committer_from_env():
    """Provider-agnostic committer selection (docs/cloud-portability.md):
    CLOUD_PROVIDER=azure -> Blob, =aws -> S3; unset keeps legacy behavior
    (S3 if DATA_LAKE_BUCKET is set, else the local filesystem)."""
    provider = os.getenv("CLOUD_PROVIDER", "")
    if provider == "azure":
        account_url = os.environ["BLOB_ACCOUNT_URL"]
        container = os.environ["BLOB_CONTAINER"]
        return BlobCommitter(account_url, container)
    if provider == "aws":
        return S3Committer(os.environ["DATA_LAKE_BUCKET"])
    if provider:
        raise ValueError(f"unknown CLOUD_PROVIDER {provider!r} (want aws or azure)")

    bucket = os.getenv("DATA_LAKE_BUCKET")
    if bucket:
        return S3Committer(bucket)
    return LocalCommitter(os.getenv("LOCAL_DATA_DIR", "./data"))
