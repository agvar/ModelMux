# ModelMux
> Turn an AWS account's Bedrock access into a metered service that multiple customers can share safely

AWS Bedrock service lets users send text to an AI model and get an answer back.The limits and bills are set per AWS account and AI Model used, as tokens and requests per minute , not per users. 
## Why ModelMux ?

If an organization wants to offer Bedrock to multiple customers or teams within the same AWS account, Bedrock on its own is unable to answer the following:

1. **Who is calling AWS Bedrock?** Someone outside of AWS would need AWS credientials to call Bedrock. ModelMux gives each customer a unique API key instead.
2. **How much can each customer use?** One heavy user can use up the shared limit or run up the bill for the AWS account.ModelMux gives each customer a token budget and displays what is left.
3. **What model should the customer get?** Users can set the model they want to use 
4. **What happens when Bedrock fails?** ModelMux retries,falls back to another option or returns an error
5. **Who pays for what?** MOdelMux records each user's usage so they can be billed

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