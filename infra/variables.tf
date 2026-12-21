variable "region" {
  description = "AWS region where resources reside"
  type        = string
  default     = "us-east-1"
}

variable "model_id" {
  description = "Bedrock model id"
  type        = string
  default     = "nova_micro"
}

variable "max_tokens" {
  description = "max tokens"
  type        = string
  default     = 0
}