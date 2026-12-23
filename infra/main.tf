terraform {
  required_providers {
    aws     = { source = "hashicorp/aws" }
    archive = { source = "hashicorp/archive" }
  }
}

provider "aws" {
  region  = var.region
  profile = "project-admin"
}

data "archive_file" "lambda" {
  type        = "zip"
  source_file = "${path.module}/../lambda_src/handler.py"
  output_path = "${path.module}/build/lambda.zip"
}


resource "aws_lambda_function" "modelmux_gateway_lambda" {
  function_name    = "modelmux-gateway"
  role             = aws_iam_role.lambda_exec_role.arn
  handler          = "handler.handler"
  runtime          = "python3.13"
  timeout          = 30
  filename         = data.archive_file.lambda.output_path
  source_code_hash = data.archive_file.lambda.output_base64sha256
  depends_on       = [aws_cloudwatch_log_group.gateway_lambda_log]

  environment {
    variables = {
      MODEL_ID   = var.model_id,
      MAX_TOKENS = var.max_tokens
    }
  }

}

resource "aws_iam_role" "lambda_exec_role" {
  name = "gateway_lambda_exec_role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "lambda.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy" "bedrock_invoke" {
  name = "gateway_lambda_bedrock_invoke"
  role = aws_iam_role.lambda_exec_role.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["bedrock:InvokeModel", "bedrock:InvokeModelWithResponseStream"]
      Resource = "arn:aws:bedrock:us-east-1::foundation-model/amazon.nova-lite-v1:0"
      },
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.gateway_lambda_log.arn}:*"
      },

    ]
  })
}

resource "aws_cloudwatch_log_group" "gateway_lambda_log" {
  name              = "/aws/lambda/modelmux-gateway"
  retention_in_days = 14
}

resource "aws_lambda_permission" "apigw" {
  statement_id  = "AllowAPIGatewayInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.modelmux_gateway_lambda.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_api_gateway_rest_api.mux.execution_arn}/*/POST/chat"
}

resource "aws_api_gateway_rest_api" "mux" {
  name        = "modelmux-gateway-rest-api"
  description = "ModelMux LLM gateway  REST API"
  endpoint_configuration {
    types = ["REGIONAL"]
  }
}

resource "aws_api_gateway_resource" "chat" {
  rest_api_id = aws_api_gateway_rest_api.mux.id
  parent_id   = aws_api_gateway_rest_api.mux.root_resource_id
  path_part   = "chat"
}

resource "aws_api_gateway_model" "chat_request" {
  rest_api_id  = aws_api_gateway_rest_api.mux.id
  name         = "ChatRequest"
  content_type = "application/json"
  schema = jsonencode({
    "$schema" = "http://json-schema.org/draft-04/schema#"
    title     = "ChatRequest"
    type      = "object"
    required  = ["prompt"]
    properties = {
      prompt     = { type = "string", minLength = 1, maxLength = 128000 }
      max_tokens = { type = "integer", minimum = 1 }
    }
  })
}

resource "aws_api_gateway_request_validator" "body" {
  name                        = "validate-body"
  rest_api_id                 = aws_api_gateway_rest_api.mux.id
  validate_request_body       = true
  validate_request_parameters = false
}

resource "aws_api_gateway_method" "chat_post" {
  rest_api_id          = aws_api_gateway_rest_api.mux.id
  resource_id          = aws_api_gateway_resource.chat.id
  http_method          = "POST"
  authorization        = "NONE"
  api_key_required     = true
  request_validator_id = aws_api_gateway_request_validator.body.id
  request_models = {
    "application/json" = aws_api_gateway_model.chat_request.name
  }
}

resource "aws_api_gateway_integration" "chat_lambda" {
  rest_api_id             = aws_api_gateway_rest_api.mux.id
  resource_id             = aws_api_gateway_resource.chat.id
  http_method             = aws_api_gateway_method.chat_post.http_method
  type                    = "AWS_PROXY"
  integration_http_method = "POST"
  uri                     = aws_lambda_function.modelmux_gateway_lambda.invoke_arn
}

resource "aws_api_gateway_deployment" "mux" {
  rest_api_id = aws_api_gateway_rest_api.mux.id
  triggers = {
    redeployment = sha1(jsonencode([
      aws_api_gateway_resource.chat.id,
      aws_api_gateway_model.chat_request.id,
      aws_api_gateway_request_validator.body.id,
      aws_api_gateway_method.chat_post.id,
      aws_api_gateway_integration.chat_lambda.id
    ]))

  }
  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_api_gateway_stage" "dev" {
  deployment_id = aws_api_gateway_deployment.mux.id
  rest_api_id   = aws_api_gateway_rest_api.mux.id
  stage_name    = "dev"
}

output "dev_invoke_url" {
  value = aws_api_gateway_stage.dev.invoke_url
}

resource "aws_api_gateway_usage_plan" "tenants" {
  name = "modelmix-tenants-plan"
  api_stages {
    api_id = aws_api_gateway_rest_api.mux.id
    stage  = aws_api_gateway_stage.dev.stage_name
  }
  throttle_settings {
    rate_limit  = 5
    burst_limit = 10
  }
  quota_settings {
    limit  = 1000
    period = "MONTH"
  }
}

resource "aws_api_gateway_api_key" "tenant_a" {
  name    = "modelmux-tenant-a"
  enabled = true
}

resource "aws_api_gateway_api_key" "tenant_b" {
  name    = "modelmux-tenant-b"
  enabled = true
}

resource "aws_api_gateway_usage_plan_key" "tenant_a" {
  key_id        = aws_api_gateway_api_key.tenant_a.id
  key_type      = "API_KEY"
  usage_plan_id = aws_api_gateway_usage_plan.tenants.id
}

resource "aws_api_gateway_usage_plan_key" "tenant_b" {
  key_id        = aws_api_gateway_api_key.tenant_b.id
  key_type      = "API_KEY"
  usage_plan_id = aws_api_gateway_usage_plan.tenants.id
}