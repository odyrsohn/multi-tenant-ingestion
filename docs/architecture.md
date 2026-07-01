# Architecture — Multi-Tenant Ingestion & PII Redaction

## High-level component & data flow

```mermaid
flowchart LR
    CLIENT[LLM app traffic\nprompts + responses] -->|POST /v1/ingest| API

    subgraph aws["AWS (Terraform: iac/)"]
        subgraph ecs["ECS Fargate"]
            API[ingestion API — Go\nper-tenant token bucket]
            WORKER[redaction worker — Python\nzero-copy streaming]
        end
        SQS[(SQS ingestion queue\nlong polling 20s)]
        DLQ[(DLQ\nredrive x5)]
        LAKE[(S3 data lake — KMS\ntenants/&lt;tenant_id&gt;/YYYY/MM/DD/)]
        IAM[per-tenant IAM policies\nprefix-scoped]
    end

    API -->|429 over budget| CLIENT
    API -->|SendMessage\n+tenant attribute| SQS
    SQS -->|poison messages| DLQ
    SQS --> WORKER
    WORKER -->|clean records| LAKE
    IAM -.->|isolation boundary| LAKE
```

## Ingestion sequence

```mermaid
sequenceDiagram
    participant C as Client
    participant A as ingestion API (Go)
    participant L as token bucket (per tenant)
    participant Q as SQS
    participant W as worker (Python)
    participant S as S3 tenants/&lt;id&gt;/...

    C->>A: POST /v1/ingest {tenant_id, prompt, response}
    A->>A: validate payload
    A->>L: Allow(tenant_id)?
    alt bucket empty
        L-->>A: false
        A-->>C: 429 + Retry-After
    else token available
        L-->>A: true (lazy refill, no timers)
        A->>Q: SendMessage(tenant attr)
        A-->>C: 202 queued
        Q->>W: ReceiveMessage (batch 10, 20s long poll)
        W->>W: zero-copy PII redaction (in place)
        W->>S: PutObject tenants/&lt;id&gt;/YYYY/MM/DD/&lt;uuid&gt;.json
        W->>Q: DeleteMessage
    end
```

## Zero-copy streaming redaction

```mermaid
flowchart TD
    IN[payload chunks] --> CARRY["carry buffer\n(chunk + 64-byte overlap tail)"]
    CARRY --> SCAN["regex scan over bytes\nemail / SSN / card+Luhn / phone / IP / VIN"]
    SCAN --> MASK["mask spans IN PLACE\nmemoryview over bytearray — no copy"]
    MASK --> EMIT["emit all but last 64 bytes"]
    MASK --> TAIL["retain 64-byte tail\n(catches boundary-straddling tokens)"]
    TAIL --> CARRY
    EMIT --> OUT[clean stream\npeak memory = O of chunk size]
```

## Secrets flow

This stack currently has no runtime secrets. When one is added it follows the
shared convention:

```mermaid
flowchart LR
    TF[Terraform declares\nSSM SecureString placeholder\nignore_changes = value] --> SSM[/SSM: /projects/\nmulti-tenant-ingestion/*/]
    OP[operator\naws ssm put-parameter --overwrite] --> SSM
    SSM -->|ECS secrets valueFrom| TASK[service task env]
```
