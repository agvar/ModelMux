# Milestone 1 Verification Log

End-to-end checks for the ModelMux API Gateway REST API (`POST /chat`), Lambda handler, IAM policy, and Terraform deployment workflow.

> **Quick debugging rule:** `{"message": "..."}` comes directly from **API Gateway** (Lambda never ran). `{"error": "..."}` comes from the **Lambda handler**.

## Test Results

| # | Test Case | Command / Payload | Result | Where It Stopped | What It Proved |
| :- | :--- | :--- | :--- | :--- | :--- |
| 1 | Happy path + usage | Valid key, `{"prompt":"...","max_tokens":300}` | `200` (`end_turn`, 1 in / 51 out) | Bedrock | Full path works; `usage` and `stopReason` parsed cleanly |
| 2 | Status-only smoke test | `-o /dev/null -w "%{http_code}\n"` | `200` | Bedrock | Clean scriptable health check |
| 3 | Parallel burst (`429`) | `seq 30 \| xargs -P 10` (`rate_limit = 5`) | `26× 200`, `4× 429` *(21 → 4 → 5)* | API Gateway usage plan / Bedrock | Throttling kicked in mid-burst, then recovered as tokens refilled |
| 4 | Missing API key | Valid body, no `x-api-key` | `403` `{"message":"Forbidden"}` | API Gateway | Unauthenticated callers blocked before Lambda |
| 5 | Invalid API key + bad body | Bad key (`$key_abc`), `{"prompted":"..."}` | `403` `{"message":"Forbidden"}` | API Gateway | API key check runs **before** request validation |
| 6 | No API key + bad body | No key, `{"prompted":"..."}` | `403` `{"message":"Forbidden"}` | API Gateway | Confirmed auth precedes schema validation |
| 7 | Valid key + bad body | Valid key, `{"prompted":"..."}` | `400` `{"message":"Invalid request body"}` | API Gateway | JSON Schema catches wrong keys before Lambda |
| 8 | Output truncation | 78-token prompt, `"max_tokens": 1` | `200` (`"Transformers"`, `stopReason: "max_tokens"`, 79 total tokens) | Bedrock output cap | Hard cap stops mid-answer; input + output tokens are still billed |
| 9 | Context overflow (no `maxLength`) | `"hello " * 200_000` piped with `-d @-` | `502` `ValidationException` | Bedrock | Bedrock rejects oversized input instead of silently truncating |
| 10 | Context overflow (`maxLength` added, `.id` trigger) | Same 200K-word payload | `502` `ValidationException` | Bedrock | **Stale deployment snapshot:** in-place schema edit didn't redeploy |
| 11 | Context overflow (`maxLength` + full-object trigger) | Same 200K-word payload | `400` `{"message":"Invalid request body"}` | API Gateway | Fixed: oversized prompt rejected before Lambda or Bedrock |
| 12 | Non-JSON `Content-Type` | `content-type: text/plain` | `400` `{"error":"Invalid json in request body"}` | Lambda | API Gateway bypassed JSON Schema for `text/plain`; Lambda assumed JSON |
| 13 | IAM mismatch | Policy pointed to Nova Lite instead of target model | `502` `AccessDeniedException` | Bedrock | Least-privilege IAM policy is actively enforced |
| 14 | Infrastructure drift | Edited console `rate_limit` to `15`; ran `terraform plan` | `~ rate_limit = 15 -> 5` (`0 add, 1 change, 0 destroy`) | Terraform plan | Drift detected and proposed in-place revert to `.tf` source of truth |

## Pending Fix / Re-test

- **`Retry-After` verification:** Re-run with `-i` (or `-D - -o /dev/null`) so response headers are visible, and confirm both Lambda `429` responses and API Gateway usage-plan `429` responses (`aws_api_gateway_gateway_response`, `response_type = "THROTTLED"`).

## Key Lessons for Future Projects

1. **Gate order is deterministic:** API key check (`403`) → usage plan throttling (`429`) → JSON Schema validator (`400`) → Lambda → Bedrock.
2. **Always hash full resource objects in deployment triggers:** Hashing only `.id` misses in-place updates to `aws_api_gateway_model` and `aws_api_gateway_request_validator`.
3. **JSON Schema only validates matching `Content-Type`s:** Unmapped types like `text/plain` slip straight through to Lambda unless blocked or explicitly handled.
4. **Separate character limits from token limits:** `maxLength` stops obviously huge strings cheaply at the edge, but Lambda/Bedrock error handling still needs to cover token-dense prompts.
