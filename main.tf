/**
 * Service Requests -- a generic ticket-submission app, end to end on a laptop.
 *
 *   make up            deploy to LocalStack
 *   make open          open the web app in the browser
 *   make test          unit (mocked) + integration (live) tests
 *   make destroy       tear it down
 *
 * Backend (API Gateway + Lambda + DynamoDB + SQS) comes from the
 * request-service module; the web front end (S3 static website) is in web.tf.
 * No AWS account, no pipeline, no waiting.
 */
module "service" {
  source = "./modules/request-service"

  service_name              = var.service_name
  stage                     = var.stage
  attachment_retention_days = 30
  max_receive_count         = 5
}

locals {
  # On LocalStack the API is reached through the edge port; on real AWS use the
  # stage's own invoke URL. Either way the browser gets the right one via
  # config.js (see web.tf).
  api_url = (
    var.localstack_endpoint != null
    ? "${var.localstack_endpoint}/_aws/execute-api/${module.service.api_id}/${module.service.api_stage_name}"
    : module.service.api_invoke_url
  )
}
