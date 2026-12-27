# ModelMux

> Turn an AWS account's Amazon Bedrock access into a metered service that multiple customers can share safely.

> [!NOTE]
> Milestone 1(M1) complete. Subsequent milestones are in progress.

Amazon Bedrock lets users send text to an AI model and get an answer back. The limits and bills are set per AWS account and AI model used, as tokens and requests per minute—not per user.

## Why ModelMux?

If an organization wants to offer Amazon Bedrock to multiple customers or teams within the same AWS account, Bedrock on its own is unable to answer the following:

1. **Who is calling Amazon Bedrock?** Someone outside of AWS would need AWS credentials to call Amazon Bedrock. ModelMux gives each customer a unique API key instead.(*implemented*)
2. **How much can each customer use?** One heavy user can use up the shared limit or run up the bill for the AWS account. ModelMux gives each customer a token budget and displays what is left.(*in progress*)
3. **What model should the customer get?** Users can set the model they want to use.(*in progress*)
4. **What happens when Bedrock fails?** ModelMux retries, falls back to another option, or returns an error.(*in progress*)
5. **Who pays for what?** ModelMux records each user's usage so they can be billed.(*in progress*)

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
3. Run `terraform init` and `terraform apply` from `infra/` .
4. Run the steps below in your terminal.

### 1. Export the API URL and keys

```bash
# API Gateway invoke URL
export API_URL="$(terraform output -raw dev_invoke_url)"

# Retrieve API Gateway key values (add --region <region> if your profile has no default)
aws apigateway get-api-keys \
  --profile <profile_name> \
  --include-values \
  --query "items[].[name,value]" \
  --output text

export KEY_A="<tenant-a key value>"
export KEY_B="<tenant-b key value>"
```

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
  curl -s -w "%{http_code}\n" \
  -X POST "$API_URL/chat" \
  -H "x-api-key: $KEY_A" \
  -H "content-type: application/json" \
  -d '{"prompt": "hi"}'
```
## API Contract

All requests go to `POST $API_URL/chat` with `x-api-key: <tenant-key>` and `Content-Type: application/json`.

### Request Body

```json
{
  "prompt": "Explain what ModelMux does in one sentence.",
  "max_tokens": 200
}
```

| Field | Type | Required | Constraints |
| :--- | :--- | :--- | :--- |
| `prompt` | string | Yes | `minLength: 1`, `maxLength: <your schema limit>` characters *(not tokens)* |
| `max_tokens` | integer | No | Caps output length only *(falls back to the Lambda default if omitted)* |

### Success Response (`200 OK`)

```json
{
  "text": "ModelMux puts per-tenant API keys, limits, and usage tracking in front of Amazon Bedrock.",
  "usage": {
    "inputTokens": 12,
    "outputTokens": 19,
    "totalTokens": 31
  },
  "stopReason": "end_turn"
}
```

* **`stopReason: "end_turn"`** means the model stopped naturally; **`"max_tokens"`** means generation hit the output cap and may be truncated (HTTP is still `200`, and both input and output tokens are billed).

### Error Table

> **Debugging shortcut:** `{"message": "..."}` comes directly from **API Gateway** (Lambda never ran). `{"error": "..."}` comes from the **Lambda handler**.

| Status | Sent By | Lambda Ran? | Tokens Billed? | Body / Cause |
| :--- | :--- | :--- | :--- | :--- |
| `400` | API Gateway | No | No | `{"message": "Invalid request body"}` — a missing `prompt`, an empty `prompt`, a `prompt` over `maxLength`, and a `max_tokens` that isn't an integer or is under 1 |
| `400` | Lambda | Yes | No | `{"error": "Invalid json in request body"}` — malformed JSON or unmapped `Content-Type` (e.g., `text/plain`) bypassed schema validation |
| `403` | API Gateway | No | No | `{"message": "Forbidden"}` — missing or invalid `x-api-key` *(checked before body validation)* |
| `429` | API Gateway | No | No | Usage-plan rate/burst `{"message":"Too Many Requests"}` or quota (`Limit Exceeded`) hit *(no `Retry-After` unless configured via `aws_api_gateway_gateway_response`)* |
| `429` | Lambda *(Bedrock)* | Yes | No | `{"error": "Too many requests. Please retry shortly"}` with `Retry-After: 5` — Bedrock `ThrottlingException` (account RPM/TPM limit) |
| `503` | Lambda  | Yes | No | `{"error": "Model is unavailable currently. Check the cloudwatch logs for <aws_request_id>"}`- Amazon bedrock is not available. Retry with `Retry-After: 5`|
| `400` | Lambda | Yes | No | `{"error": "Request rejected: Input invalid or too long for this model"}` - ValidationException error the input was rejected by Bedrock, for example too long for the model's context, which can happen when a JSON body sent as `text/plain` skips `maxLength` |
| `400` | Lambda  | Yes | No | `{"error": "'prompt' must be a non-empty string"}`- request prompt is empty and JSON body sent with a non-JSON `Content-Type`|
| `400` | Lambda  | Yes | No | `{"error": "max_tokens must be a positive integer"}`- request max tokens is zero or a negative number or a not an integer  for a JSON body sent with a non-JSON `Content-Type`|
| `500` | Lambda | Yes | No | `{"error": "There is an issue with model access.Check the cloudwatch logs for <aws_request_id>"}`- AccessDeniedException with AWS Bedrock model|
| `502` | Lambda | Yes | No | `{"error": "Error accessing the Server. Please retry shortly"}` - Unexpected server error|


## Cost and Cleanup

This stack is serverless (API Gateway, Lambda, and on-demand Bedrock tokens), so idle infrastructure has no hourly compute charge—the main cost risk is runaway token usage during load tests or a leaked API key.

### Guardrails & Budget Alert

* **Set an AWS Budget alert** in **Billing and Cost Management → Budgets** (for example, a `$5` or `$10` monthly cost budget with email alerts at 50%, 80%, and 100% actual/forecasted spend).

### Teardown After Testing

```bash
terraform destroy
```

After `terraform destroy` completes:
1. Run `terraform state list` to confirm no managed resources remain.
2. Check **CloudWatch → Log groups** for any orphaned `/aws/lambda/<function-name>` log group created outside Terraform (and keep `retention_in_days` set—e.g., `7` or `14` days—so logs expire automatically).

## Lessons Learned

* **Hashing `.id` left deployments silently stale:** Updating `maxLength` on `aws_api_gateway_model` happened in place, so the model's `.id` never changed. Because `aws_api_gateway_deployment.triggers` only hashed resource `.id` values, `terraform apply` succeeded while the stage kept serving the old schema—letting a 200K-word prompt slip through to Bedrock (`502 ValidationException`). Hashing full resource objects with `sha1(jsonencode([...]))` and `create_before_destroy = true` fixed it.
* **JSON Schema only validates matching `Content-Type`s:** Unmapped types like `text/plain` are not caught by the API model and are handled in the lambda handler

[Verification Log](docs/milestone-1-verification.md)