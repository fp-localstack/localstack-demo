variable "service_name" {
  description = "Logical service name, e.g. \"service-requests\"."
  type        = string
}

variable "stage" {
  description = "Deployment stage this instance belongs to: dev | uat | prod."
  type        = string
}

variable "attachment_retention_days" {
  description = "Days to retain objects in the attachments bucket. 0 disables expiry."
  type        = number
  default     = 30
}

variable "max_receive_count" {
  description = "Number of receives before a triage message is moved to the DLQ."
  type        = number
  default     = 5
}

variable "api_stage_name" {
  description = "API Gateway stage name (the first path segment of the API URL)."
  type        = string
  default     = "v1"
}
