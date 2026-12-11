/**
 * request-service
 * ---------------
 * A small, generic service-request / ticket-submission backend:
 *
 *   API Gateway (REST)  ->  Lambda  ->  DynamoDB  (requests table)
 *                                  \->  SQS       (triage queue + DLQ)
 *
 *   S3 attachments bucket (versioned, encrypted, 30-day expiry)
 *   IAM execution role scoped to exactly the resources above
 *
 * The web front end (S3 static website) lives in the root module, because it
 * needs this module's API URL baked into its config.
 *
 * The point of the demo is not these particular resources; it is that a module
 * like this can be provisioned and asserted against in seconds on a laptop,
 * instead of waiting on a pipeline to reach a real AWS account.
 */

locals {
  prefix              = "${var.service_name}-${var.stage}"
  requests_table_name = "${local.prefix}-requests"

  tags = {
    Service   = var.service_name
    Stage     = var.stage
    ManagedBy = "terraform"
    Owner     = "platform-team"
  }

  # The execution role's inline policy, built as plain data so the compliance
  # assertion ("no wildcard actions, no wildcard resources") can be unit tested
  # without provisioning anything at all.
  execution_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "Attachments"
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject"]
        Resource = "${aws_s3_bucket.attachments.arn}/*"
      },
      {
        Sid    = "Requests"
        Effect = "Allow"
        Action = [
          "dynamodb:GetItem",
          "dynamodb:PutItem",
          "dynamodb:Query",
          "dynamodb:UpdateItem",
        ]
        # DEMO BREAK 1 (unit tests) -- revert by swapping these two lines back
        #Resource = aws_dynamodb_table.requests.arn
        Resource = "*"
      },
      {
        Sid    = "Triage"
        Effect = "Allow"
        Action = [
          "sqs:SendMessage",
          "sqs:ReceiveMessage",
          "sqs:DeleteMessage",
          "sqs:GetQueueAttributes",
        ]
        Resource = [aws_sqs_queue.triage.arn, aws_sqs_queue.dlq.arn]
      },
      {
        Sid      = "Logs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.api.arn}:*"
      },
    ]
  })
}

# --- Attachments -----------------------------------------------------------

resource "aws_s3_bucket" "attachments" {
  bucket_prefix = "${local.prefix}-attachments-"
  force_destroy = true
  tags          = merge(local.tags, { Component = "attachments" })
}

resource "aws_s3_bucket_versioning" "attachments" {
  bucket = aws_s3_bucket.attachments.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "attachments" {
  bucket = aws_s3_bucket.attachments.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "attachments" {
  count  = var.attachment_retention_days > 0 ? 1 : 0
  bucket = aws_s3_bucket.attachments.id

  rule {
    id     = "expire-attachments"
    status = "Enabled"
    filter {
      prefix = "" # whole bucket
    }
    expiration {
      days = var.attachment_retention_days
    }
  }
}

# --- Requests table --------------------------------------------------------
#
# Single partition ("REQUEST"), sort key "<ISO timestamp>#<request id>" so a
# Query returns the newest requests first. The Lambda writes these keys as
# "pk" and "sk" -- see src/index.mjs. The table's key schema has to agree.

locals {
  # DEMO BREAK 3 (integration tests) -- revert by swapping these two lines back
  #requests_sort_key = "sk"
  requests_sort_key = "requestId"
}

resource "aws_dynamodb_table" "requests" {
  name         = local.requests_table_name
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "pk"
  range_key    = local.requests_sort_key

  attribute {
    name = "pk"
    type = "S"
  }
  attribute {
    name = local.requests_sort_key
    type = "S"
  }
  # DEMO BREAK 2 (deploy) -- declared, but not used in any key or index
  attribute {
    name = "requesterEmail"
    type = "S"
  }

  point_in_time_recovery {
    enabled = true
  }

  tags = merge(local.tags, { Component = "requests" })
}

# --- Triage queue + DLQ ----------------------------------------------------

resource "aws_sqs_queue" "dlq" {
  name                      = "${local.prefix}-triage-dlq"
  message_retention_seconds = 1209600 # 14 days
  tags                      = merge(local.tags, { Component = "dlq" })
}

resource "aws_sqs_queue" "triage" {
  name                       = "${local.prefix}-triage"
  visibility_timeout_seconds = 60
  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq.arn
    maxReceiveCount     = var.max_receive_count
  })
  tags = merge(local.tags, { Component = "triage" })
}

# --- Execution role --------------------------------------------------------

resource "aws_iam_role" "exec" {
  name = "${local.prefix}-exec"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
  tags = merge(local.tags, { Component = "exec" })
}

# Scoped to the resources this module owns -- no wildcards.
resource "aws_iam_role_policy" "exec" {
  name   = "${local.prefix}-exec-policy"
  role   = aws_iam_role.exec.id
  policy = local.execution_policy
}

# --- API Lambda ------------------------------------------------------------

data "archive_file" "api" {
  type        = "zip"
  source_file = "${path.module}/src/index.mjs"
  output_path = "${path.module}/.build/api.zip"
}

resource "aws_cloudwatch_log_group" "api" {
  name              = "/aws/lambda/${local.prefix}-api"
  retention_in_days = 14
  tags              = merge(local.tags, { Component = "api" })
}

resource "aws_lambda_function" "api" {
  function_name    = "${local.prefix}-api"
  role             = aws_iam_role.exec.arn
  runtime          = "nodejs22.x"
  handler          = "index.handler"
  filename         = data.archive_file.api.output_path
  source_code_hash = data.archive_file.api.output_base64sha256
  timeout          = 15
  memory_size      = 256

  environment {
    variables = {
      # The table name is passed as a string, not as a reference to the table
      # resource. The API Gateway deployment below is create_before_destroy,
      # and Terraform pushes that down through everything it depends on: a
      # direct reference here would make a table replacement create the new
      # table first and collide on the name.
      REQUESTS_TABLE   = local.requests_table_name
      TRIAGE_QUEUE_URL = aws_sqs_queue.triage.url
    }
  }

  depends_on = [aws_cloudwatch_log_group.api]
  tags       = merge(local.tags, { Component = "api" })
}

# --- API Gateway (REST, Lambda proxy) --------------------------------------

resource "aws_api_gateway_rest_api" "api" {
  name = "${local.prefix}-api"
  endpoint_configuration {
    types = ["REGIONAL"]
  }
  tags = merge(local.tags, { Component = "api" })
}

resource "aws_api_gateway_resource" "requests" {
  rest_api_id = aws_api_gateway_rest_api.api.id
  parent_id   = aws_api_gateway_rest_api.api.root_resource_id
  path_part   = "requests"
}

# ANY -> Lambda, including the browser's CORS preflight (OPTIONS), which the
# function answers itself.
resource "aws_api_gateway_method" "requests_any" {
  rest_api_id   = aws_api_gateway_rest_api.api.id
  resource_id   = aws_api_gateway_resource.requests.id
  http_method   = "ANY"
  authorization = "NONE"
}

resource "aws_api_gateway_integration" "requests_any" {
  rest_api_id             = aws_api_gateway_rest_api.api.id
  resource_id             = aws_api_gateway_resource.requests.id
  http_method             = aws_api_gateway_method.requests_any.http_method
  type                    = "AWS_PROXY"
  integration_http_method = "POST"
  uri                     = aws_lambda_function.api.invoke_arn
}

resource "aws_api_gateway_deployment" "api" {
  rest_api_id = aws_api_gateway_rest_api.api.id

  triggers = {
    redeploy = sha1(jsonencode([
      aws_api_gateway_resource.requests.id,
      aws_api_gateway_method.requests_any.id,
      aws_api_gateway_integration.requests_any.id,
      aws_api_gateway_integration.requests_any.uri,
    ]))
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_api_gateway_stage" "api" {
  rest_api_id   = aws_api_gateway_rest_api.api.id
  deployment_id = aws_api_gateway_deployment.api.id
  stage_name    = var.api_stage_name
  tags          = merge(local.tags, { Component = "api" })
}

resource "aws_lambda_permission" "apigw" {
  statement_id  = "AllowApiGatewayInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_api_gateway_rest_api.api.execution_arn}/*/*/requests"
}
