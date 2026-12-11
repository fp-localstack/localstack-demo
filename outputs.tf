output "website_url" {
  description = "Open this in a browser."
  value       = local.website_url
}

output "website_bucket_name" {
  value = aws_s3_bucket.web.id
}

output "api_url" {
  value = local.api_url
}

output "attachments_bucket_name" {
  value = module.service.attachments_bucket_name
}

output "requests_table_name" {
  value = module.service.requests_table_name
}

output "triage_queue_url" {
  value = module.service.triage_queue_url
}

output "dead_letter_queue_url" {
  value = module.service.dead_letter_queue_url
}

output "execution_role_arn" {
  value = module.service.execution_role_arn
}

output "api_function_name" {
  value = module.service.api_function_name
}

# Same site via LocalStack's path-style S3 URL -- use it if your network's DNS
# won't resolve *.localhost.localstack.cloud to 127.0.0.1.
output "website_url_path_style" {
  value = var.localstack_endpoint != null ? "${var.localstack_endpoint}/${aws_s3_bucket.web.id}/index.html" : "https://${aws_s3_bucket.web.bucket_regional_domain_name}/index.html"
}
