```mermaid
flowchart LR
  C["Tenant apps (x-api-key)"] --> G["API Gateway REST: validator + usage plan"]
  G -->|valid requests only| L["Lambda gateway"]
  L -->|M1| B["Bedrock Converse: Nova Micro / Lite"]
  L -.->|M2| A["AppConfig: tenant to model table"]
  L -.->|M3| R["Router: cascade or Prompt Routing"]
  R -.->|M4| S["Step Functions: timeouts + retries"]
  S -.-> D[("DynamoDB: circuit breaker")]
  S -.-> B
  L -.->|M5 usage event| Q["SQS"]
  Q -.-> M[("DynamoDB usage + CloudWatch")]
  T["Terraform (.tf files + state)"] -.-> G
  T -.-> L
```




```mermaid
  sequenceDiagram
  participant C as Client (tenant-a key)
  participant G as API Gateway
  participant L as Lambda
  participant B as Bedrock Converse
  C->>G: POST /chat, x-api-key, JSON body
  Note over G: key check, usage plan limits, body validated against JSON schema
  Note over G: any failure here returns 403 / 429 / 400 and Lambda never runs
  G->>L: proxy event
  L->>B: converse(modelId, messages, inferenceConfig.maxTokens)
  B-->>L: output.message, stopReason, usage
  L-->>G: statusCode 200, body with text + usage
  G-->>C: 200 text + token usage
```