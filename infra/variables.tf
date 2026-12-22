variable "region" {
  description = "AWS region where resources reside"
  type        = string
  default     = "us-east-1"
}

variable "model_id" {
  description = "Bedrock model id"
  type        = string
  default     = "amazon.nova-micro-v1:0"
}

variable "max_tokens" {
  description = "max tokens"
  type        = number
  default     = 200
}