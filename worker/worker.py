"""PII redaction worker.

Consumes ingestion records from SQS (or a local JSONL file in dev mode),
streams prompt/response bodies through the zero-copy redactor, and commits
clean records to tenant-isolated long-term storage.
"""

from __future__ import annotations

import argparse
import json
import logging
import os
import signal
import sys

from redaction import StreamingRedactor
from storage import committer_from_env

logging.basicConfig(
    level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s %(message)s"
)
log = logging.getLogger("worker")

_running = True


def _stop(*_):
    global _running
    _running = False


def process_record(record: dict, redactor: StreamingRedactor) -> dict:
    """Redact PII from a single record; returns the clean record."""
    tenant_id = record["tenant_id"]
    clean = dict(record)
    for field in ("prompt", "response"):
        value = record.get(field)
        if not value:
            continue
        buf = bytearray(value, "utf-8")
        hits = redactor.redact_inplace(buf)
        clean[field] = buf.decode("utf-8", errors="replace")
        if hits:
            log.info(
                "redacted %d PII span(s) in %s for tenant=%s", hits, field, tenant_id
            )
    clean["pii_redacted"] = True
    return clean


def run_sqs_loop(queue_url: str) -> None:
    import boto3  # deferred: local mode must not require AWS deps

    sqs = boto3.client("sqs")
    redactor = StreamingRedactor()
    committer = committer_from_env()
    log.info("polling %s", queue_url)

    while _running:
        resp = sqs.receive_message(
            QueueUrl=queue_url,
            MaxNumberOfMessages=10,
            WaitTimeSeconds=20,
        )
        for msg in resp.get("Messages", []):
            try:
                record = json.loads(msg["Body"])
                clean = process_record(record, redactor)
                committer.commit(record["tenant_id"], clean)
                sqs.delete_message(
                    QueueUrl=queue_url, ReceiptHandle=msg["ReceiptHandle"]
                )
            except (KeyError, ValueError) as exc:
                # Poison message: leave for the redrive policy to move to DLQ.
                log.error("unprocessable message %s: %s", msg.get("MessageId"), exc)


def run_local(path: str) -> None:
    """Dev mode: process a JSONL file instead of SQS."""
    redactor = StreamingRedactor()
    committer = committer_from_env()
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if not line:
                continue
            record = json.loads(line)
            clean = process_record(record, redactor)
            committer.commit(record["tenant_id"], clean)
    log.info(
        "done: %d bytes scanned, hits=%s",
        redactor.stats.bytes_processed,
        redactor.stats.hits,
    )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--local-file", help="process a local JSONL file instead of SQS"
    )
    args = parser.parse_args(argv)

    signal.signal(signal.SIGINT, _stop)
    signal.signal(signal.SIGTERM, _stop)

    if args.local_file:
        run_local(args.local_file)
        return 0

    queue_url = os.getenv("SQS_QUEUE_URL")
    if not queue_url:
        parser.error("SQS_QUEUE_URL is required unless --local-file is given")
    run_sqs_loop(queue_url)
    return 0


if __name__ == "__main__":
    sys.exit(main())
