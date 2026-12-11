output "attachments_bucket_name" {
  value = aws_s3_bucket.attachments.id
}

output "requests_table_name" {
  value = aws_dynamodb_table.requests.name
}

output "triage_queue_url" {
  value = aws_sqs_queue.triage.url
}

output "dead_letter_queue_url" {
  value = aws_sqs_queue.dlq.url
}

output "execution_role_arn" {
  value = aws_iam_role.exec.arn
}

output "api_function_name" {
  value = aws_lambda_function.api.function_name
}

output "api_id" {
  value = aws_api_gateway_rest_api.api.id
}

output "api_stage_name" {
  value = aws_api_gateway_stage.api.stage_name
}

# Real-AWS invoke URL. On LocalStack the root module builds its own URL.
output "api_invoke_url" {
  value = aws_api_gateway_stage.api.invoke_url
}

# Exposed so the compliance gate can be asserted on directly.
output "execution_policy" {
  value = aws_iam_role_policy.exec.policy
}
