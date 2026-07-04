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

import obslog
from redaction import StreamingRedactor
from storage import committer_from_env

log = obslog.configure("redaction-worker")

_running = True


def _stop(*_):
    global _running
    _running = False


def process_record(record: dict, redactor: StreamingRedactor) -> dict:
    """Redact PII from a single record; returns the clean record."""
    tenant_id = record["tenant_id"]
    clean = dict(record)
    total_hits = 0
    kind_hits_before = dict(redactor.stats.hits)

    for field in ("prompt", "response"):
        value = record.get(field)
        if not value:
            continue
        buf = bytearray(value, "utf-8")
        hits = redactor.redact_inplace(buf)
        clean[field] = buf.decode("utf-8", errors="replace")
        total_hits += hits

    clean["pii_redacted"] = True

    if total_hits:
        kind_hits = {
            k: redactor.stats.hits.get(k, 0) - kind_hits_before.get(k, 0)
            for k in redactor.stats.hits
        }
        kind_hits = {k: v for k, v in kind_hits.items() if v}
        fields = {
            "tenant_id": tenant_id,
            "record_id": record.get("record_id"),
            "lang": record.get("lang"),
            "client_platform": (record.get("client") or {}).get("platform"),
            "serving_model": record.get("model"),
            "hits": total_hits,
            "hits_by_kind": kind_hits,
        }
        obslog.log_event(
            log, "record_redacted", **{k: v for k, v in fields.items() if v}
        )
    return clean


def run_sqs_loop(queue_url: str) -> None:
    import boto3  # deferred: local mode must not require AWS deps

    sqs = boto3.client("sqs")
    redactor = StreamingRedactor()
    committer = committer_from_env()
    obslog.log_event(log, "worker_polling", provider="aws", queue_url=queue_url)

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
                obslog.log_event(
                    log,
                    "record_unprocessable",
                    level=logging.ERROR,
                    failure_mode="poison_message",
                    message_id=msg.get("MessageId"),
                    error=str(exc),
                )


def handle_servicebus_message(msg, receiver, redactor, committer) -> bool:
    """Process one Service Bus message; returns True when committed.

    Poison messages are dead-lettered EXPLICITLY — richer than SQS, where
    the redrive policy only kicks in after repeated silent failures
    (documented in docs/cloud-portability.md).
    """
    try:
        record = json.loads(
            b"".join(msg.body) if not isinstance(msg.body, (bytes, str)) else msg.body
        )
        clean = process_record(record, redactor)
        committer.commit(record["tenant_id"], clean)
        receiver.complete_message(msg)
        return True
    except (KeyError, ValueError) as exc:
        obslog.log_event(
            log,
            "record_unprocessable",
            level=logging.ERROR,
            failure_mode="poison_message",
            message_id=getattr(msg, "message_id", None),
            error=str(exc),
        )
        receiver.dead_letter_message(
            msg, reason="poison_message", error_description=str(exc)[:256]
        )
        return False


def run_servicebus_loop(namespace: str, queue_name: str) -> None:
    """Azure translation of run_sqs_loop (CLOUD_PROVIDER=azure)."""
    from azure.identity import DefaultAzureCredential  # deferred
    from azure.servicebus import ServiceBusClient  # deferred

    redactor = StreamingRedactor()
    committer = committer_from_env()
    obslog.log_event(
        log, "worker_polling", provider="azure", namespace=namespace, queue=queue_name
    )

    client = ServiceBusClient(namespace, credential=DefaultAzureCredential())
    with client, client.get_queue_receiver(queue_name) as receiver:
        while _running:
            for msg in receiver.receive_messages(
                max_message_count=10, max_wait_time=20
            ):
                handle_servicebus_message(msg, receiver, redactor, committer)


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
    obslog.log_event(
        log,
        "worker_sweep_summary",
        bytes_processed=redactor.stats.bytes_processed,
        hits_by_kind=redactor.stats.hits,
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

    # Provider-agnostic consume-loop selection (docs/cloud-portability.md):
    # CLOUD_PROVIDER=azure -> Service Bus; aws/legacy -> SQS.
    provider = os.getenv("CLOUD_PROVIDER", "")
    if provider == "azure":
        namespace = os.getenv("SERVICEBUS_NAMESPACE")
        queue_name = os.getenv("SERVICEBUS_QUEUE")
        if not namespace or not queue_name:
            parser.error(
                "CLOUD_PROVIDER=azure requires SERVICEBUS_NAMESPACE and SERVICEBUS_QUEUE"
            )
        run_servicebus_loop(namespace, queue_name)
        return 0

    queue_url = os.getenv("SQS_QUEUE_URL")
    if not queue_url:
        parser.error("SQS_QUEUE_URL is required unless --local-file is given")
    run_sqs_loop(queue_url)
    return 0


if __name__ == "__main__":
    sys.exit(main())
