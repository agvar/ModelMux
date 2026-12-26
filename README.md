# ModelMux

> Turn an AWS account's Amazon Bedrock access into a metered service that multiple customers can share safely.

> [!NOTE]
> Milestone 1 complete. Working on Milestone 2.

Amazon Bedrock lets users send text to an AI model and get an answer back. The limits and bills are set per AWS account and AI model used, as tokens and requests per minute—not per user.

## Why ModelMux?

If an organization wants to offer Amazon Bedrock to multiple customers or teams within the same AWS account, Bedrock on its own is unable to answer the following:

1. **Who is calling Amazon Bedrock?** Someone outside of AWS would need AWS credentials to call Amazon Bedrock. ModelMux gives each customer a unique API key instead.
2. **How much can each customer use?** One heavy user can use up the shared limit or run up the bill for the AWS account. ModelMux gives each customer a token budget and displays what is left.
3. **What model should the customer get?** Users can set the model they want to use.
4. **What happens when Bedrock fails?** ModelMux retries, falls back to another option, or returns an error.
5. **Who pays for what?** ModelMux records each user's usage so they can be billed.

## Architecture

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

*Solid arrows indicate implemented components (`M1`); dotted arrows indicate planned milestones (`M2`–`M5`).*

## Request Flow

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

## Quickstart

1. Create an AWS account and configure an AWS CLI profile with a default Region.
2. Install Terraform.
3. Run `terraform init` and `terraform apply` from your Terraform directory.
4. Run the steps below in your terminal.

### 1. Export the API URL and keys

```bash
# API Gateway invoke URL
export API_URL="$(terraform output -raw invoke_url)"

# Retrieve API Gateway key values (add --region <region> if your profile has no default)
aws apigateway get-api-keys \
  --profile <profile_name> \
  --include-values \
  --query "items[].[name,value]" \
  --output text

export KEY_A="<tenant-a key value>"
export KEY_B="<tenant-b key value>"
```

> [!WARNING]
> `--include-values` prints live tenant API keys to your terminal. Avoid committing them to Git or pasting them into public issues or logs.

### 2. Send a single test request

```bash
# Call /chat and print the response body followed by the HTTP status code
curl -s -w "\n%{http_code}\n" \
  -X POST "$API_URL/chat" \
  -H "x-api-key: $KEY_A" \
  -H "content-type: application/json" \
  -d '{"prompt": "Explain what ModelMux does in one sentence.", "max_tokens": 200}'
```

### 3. Fire parallel requests (429 rate-limit test)

```bash
# Send 30 requests (up to 10 in parallel) and print each HTTP status code
seq 30 | xargs -P 10 -I{} \
  curl -s -o /dev/null -w "%{http_code}\n" \
  -X POST "$API_URL/chat" \
  -H "x-api-key: $KEY_A" \
  -H "content-type: application/json" \
  -d '{"prompt": "hi"}'
```

*Tip: Pipe the last command to `| sort | uniq -c` to tally status codes (and on macOS, add `-S 1024` after `-I{}` if BSD `xargs` reports `command line cannot be assembled, too long`).*
