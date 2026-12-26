import json
import os
import boto3
from botocore.exceptions import ClientError

bedrock = boto3.client("bedrock-runtime")
MODEL_ID = os.environ.get(("MODEL_ID"))
DEFAULT_MAX_TOKENS = int(os.environ.get("MAX_TOKENS"))

def __api_response(status_code:int,payload:dict, headers:dict[str,str] | None =None )->dict:
    response_headers = {"Content-Type":"application/json"}
    if headers:
         response_headers.update(headers)
    return {
        "statusCode" : status_code,
        "headers" : response_headers,
        "body" : json.dumps(payload)
    }

def handler(event,context):
        raw_body = event.get("body")
        if raw_body is None:
            return __api_response(400,{"error": "Request body is required"})
        
        if isinstance(raw_body,str):
            try:
                 body = json.loads(raw_body)
            except json.JSONDecodeError as e:
                 return __api_response(400,{"error": "Invalid json in request body"})
                 
        prompt = body.get("prompt")
        if not prompt or not isinstance(prompt,str):
            return __api_response(400,{"error": "'prompt' must be a non-empty string"})
        
        requested_tokens = body.get("max_tokens",DEFAULT_MAX_TOKENS)
        try:
             max_tokens = min(int(requested_tokens),DEFAULT_MAX_TOKENS)
             if max_tokens <= 0:
                  raise ValueError
        except (TypeError,ValueError) as e:
             return __api_response(400,{"error": "max_tokens must be a positive integer"})
             

        try:
            response = bedrock.converse(
                modelId= MODEL_ID,
                messages = [{"role": "user", "content" : [{"text":prompt}]}],
                inferenceConfig={"maxTokens" : max_tokens}
            )
        except ClientError as e :
            error_code = e.response["Error"]["Code"]
            if error_code == "ThrottlingException":
                 return __api_response(429,{"error": "Too many requests. Please retry shortly"},{"Retry-After":'5'})
            if error_code == "ServiceUnavailableException":
                 return __api_response(503,{"error": f"Model is unavailable currently. Check the cloudwatch logs for {context.aws_request_id}"},{"Retry-After":'5'})
            if error_code == "ValidationException":
                 return __api_response(400,{"error": "Request rejected: Input invalid or too long for this model"})
            if error_code == "AccessDeniedException":
                 return __api_response(500,{"error": f"There is an issue with model access.Check the cloudwatch logs for {context.aws_request_id}"})
            return __api_response(502,{"error": "Error accessing the Server. Please retry shortly"})

        content_block = response.get("output",{}).get("message",{}).get("content",[])
        output_text = next(block["text"] for block in content_block if "text" in block)

        usage = response.get("usage",{})
        stopReason = response.get("stopReason",{})
        return __api_response(
             200,
             {
             "text":output_text,
              "usage": {
                "inputTokens": usage.get("inputTokens", 0),
                "outputTokens": usage.get("outputTokens", 0),
                "totalTokens": usage.get("totalTokens", 0),
              },
              "stopReason" : stopReason
             },)
