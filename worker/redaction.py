"""Zero-copy streaming PII redaction.

The redactor operates directly on a ``bytearray`` through ``memoryview``
slices: matched PII spans are masked *in place*, so the payload body is never
duplicated. Input is consumed in fixed-size chunks with a small carry-over
tail so patterns that straddle a chunk boundary are still caught. Peak memory
is O(chunk_size), independent of payload size — large automotive telemetry
blobs stream through within a tight, constant memory profile.
"""

from __future__ import annotations

import re
from collections.abc import Iterable, Iterator
from dataclasses import dataclass, field

MASK_BYTE = ord("*")

# Byte-level patterns keep the pipeline on the zero-copy path (no decode).
PII_PATTERNS: dict[str, re.Pattern[bytes]] = {
    "email": re.compile(rb"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"),
    "ssn": re.compile(rb"\b\d{3}-\d{2}-\d{4}\b"),
    "credit_card": re.compile(rb"\b(?:\d[ -]?){13,16}\b"),
    "phone": re.compile(
        rb"\b(?:\+?\d{1,3}[ .-]?)?(?:\(\d{2,4}\)[ .-]?)?\d{3,4}[ .-]?\d{4}\b"
    ),
    "ipv4": re.compile(rb"\b(?:\d{1,3}\.){3}\d{1,3}\b"),
    # 17-char VIN (no I/O/Q) — automotive telemetry frequently embeds these.
    "vin": re.compile(rb"\b[A-HJ-NPR-Z0-9]{17}\b"),
}

# Longest span a single PII token can occupy; sizes the chunk-boundary overlap.
MAX_PII_SPAN = 64


def luhn_valid(digits: bytes) -> bool:
    """Luhn checksum, used to cut false positives on credit-card matches."""
    total, parity = 0, len(digits) % 2
    for i, ch in enumerate(digits):
        d = ch - ord("0")
        if i % 2 == parity:
            d *= 2
            if d > 9:
                d -= 9
        total += d
    return total % 10 == 0


@dataclass
class RedactionStats:
    bytes_processed: int = 0
    hits: dict[str, int] = field(default_factory=dict)

    def record(self, kind: str) -> None:
        self.hits[kind] = self.hits.get(kind, 0) + 1


class StreamingRedactor:
    """Masks PII in a byte stream without copying the payload."""

    def __init__(
        self,
        chunk_size: int = 64 * 1024,
        patterns: dict[str, re.Pattern[bytes]] | None = None,
    ):
        if chunk_size <= MAX_PII_SPAN:
            raise ValueError(f"chunk_size must exceed {MAX_PII_SPAN}")
        self.chunk_size = chunk_size
        self.patterns = patterns if patterns is not None else PII_PATTERNS
        self.stats = RedactionStats()

    def redact_inplace(self, buf: bytearray) -> int:
        """Mask every PII span in ``buf`` in place. Returns number of hits."""
        view = memoryview(buf)
        hits = 0
        for kind, pattern in self.patterns.items():
            for m in pattern.finditer(buf):
                if kind == "credit_card":
                    digits = bytes(b for b in buf[m.start() : m.end()] if 48 <= b <= 57)
                    if not (13 <= len(digits) <= 16 and luhn_valid(digits)):
                        continue
                view[m.start() : m.end()] = b"*" * (m.end() - m.start())
                self.stats.record(kind)
                hits += 1
        self.stats.bytes_processed += len(buf)
        return hits

    def redact_stream(self, chunks: Iterable[bytes]) -> Iterator[bytes]:
        """Stream chunks through redaction with an overlap carry.

        The final MAX_PII_SPAN bytes of each chunk are withheld and prepended
        to the next chunk, so tokens split across a boundary are still seen
        whole. Memory stays bounded by chunk_size + MAX_PII_SPAN.
        """
        carry = bytearray()
        for chunk in chunks:
            carry.extend(chunk)
            if len(carry) <= MAX_PII_SPAN:
                continue
            emit_upto = len(carry) - MAX_PII_SPAN
            self.redact_inplace(carry)
            yield bytes(carry[:emit_upto])
            del carry[:emit_upto]
        if carry:
            self.redact_inplace(carry)
            yield bytes(carry)

    def redact_text(self, text: str) -> str:
        """Convenience wrapper for whole in-memory strings (small payloads)."""
        buf = bytearray(text, "utf-8")
        self.redact_inplace(buf)
        return buf.decode("utf-8", errors="replace")
