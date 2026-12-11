variable "service_name" {
  description = "Logical name of the service. Prefixes every resource name."
  type        = string
  default     = "service-requests"
}

variable "stage" {
  description = "Deployment stage (dev, uat, prod)."
  type        = string
  default     = "dev"
}

variable "region" {
  description = "AWS region to deploy into."
  type        = string
  default     = "us-east-1"
}

variable "localstack_endpoint" {
  description = "LocalStack edge endpoint. Leave null to deploy to real AWS."
  type        = string
  default     = null
}
