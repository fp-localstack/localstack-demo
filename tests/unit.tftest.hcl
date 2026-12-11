# Unit tests -- `terraform test` with a mocked AWS provider.
#
# These need neither AWS nor LocalStack: mock_provider replaces the real
# provider, so every resource is "created" in memory with generated values for
# computed attributes (ARNs, IDs, URLs). They assert the *shape* of the
# infrastructure: that resources are wired together correctly and that the
# policies the module generates stay least-privilege.
#
# This is the cheapest layer of the shift-left pyramid. Run it on every save.
#
#   make unit        (terraform test -filter=tests/unit.tftest.hcl)

mock_provider "aws" {
  # The provider validates a few ARN-typed arguments even when mocked, so give
  # the resources that feed them well-formed ARNs instead of random strings.
  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::000000000000:role/mock-exec"
    }
  }
  mock_resource "aws_lambda_function" {
    defaults = {
      arn        = "arn:aws:lambda:us-east-1:000000000000:function:mock-api"
      invoke_arn = "arn:aws:apigateway:us-east-1:lambda:path/2015-03-31/functions/arn:aws:lambda:us-east-1:000000000000:function:mock-api/invocations"
    }
  }
  mock_resource "aws_api_gateway_rest_api" {
    defaults = {
      execution_arn = "arn:aws:execute-api:us-east-1:000000000000:mockapi"
    }
  }
}

# --- Root module: what the app as a whole exposes ---------------------------

run "exports_everything_the_app_and_tests_need" {
  command = apply

  assert {
    condition = alltrue([
      output.website_url != "",
      output.api_url != "",
      output.requests_table_name != "",
      output.triage_queue_url != "",
      output.dead_letter_queue_url != "",
      output.execution_role_arn != "",
    ])
    error_message = "Every app output must be populated."
  }
}

run "names_resources_with_the_service_and_stage_prefix" {
  command = apply

  assert {
    condition     = strcontains(output.requests_table_name, "service-requests") && strcontains(output.requests_table_name, "dev")
    error_message = "Requests table name must carry the service and stage: got ${output.requests_table_name}"
  }
}

run "publishes_the_web_app_with_its_api_config" {
  command = apply

  assert {
    condition     = contains(keys(aws_s3_object.web), "index.html") && contains(keys(aws_s3_object.web), "app.js")
    error_message = "index.html and app.js must be uploaded to the website bucket."
  }

  assert {
    condition     = aws_s3_object.web["index.html"].content_type == "text/html; charset=utf-8"
    error_message = "index.html must be served as text/html, or the browser will download it."
  }

  assert {
    condition     = strcontains(aws_s3_object.config.content, output.api_url)
    error_message = "config.js must point the browser at the deployed API."
  }

  assert {
    condition     = aws_s3_bucket_website_configuration.web.index_document[0].suffix == "index.html"
    error_message = "Website bucket must serve index.html as its index document."
  }
}

# --- The module itself: the component under test ---------------------------

run "attaches_a_dead_letter_queue_to_the_triage_queue" {
  command = apply

  module {
    source = "./modules/request-service"
  }

  variables {
    service_name = "assert"
    stage        = "dev"
  }

  assert {
    condition     = jsondecode(aws_sqs_queue.triage.redrive_policy).maxReceiveCount == 5
    error_message = "Triage queue must redrive to the DLQ after 5 receives."
  }

  assert {
    condition     = jsondecode(aws_sqs_queue.triage.redrive_policy).deadLetterTargetArn == aws_sqs_queue.dlq.arn
    error_message = "Triage queue must redrive to this module's DLQ."
  }
}

run "wires_the_api_function_to_its_table_and_queue" {
  command = apply

  module {
    source = "./modules/request-service"
  }

  variables {
    service_name = "assert"
    stage        = "dev"
  }

  assert {
    condition     = aws_lambda_function.api.environment[0].variables.REQUESTS_TABLE == aws_dynamodb_table.requests.name
    error_message = "API function must read and write this module's requests table."
  }

  assert {
    condition     = aws_lambda_function.api.environment[0].variables.TRIAGE_QUEUE_URL == aws_sqs_queue.triage.url
    error_message = "API function must publish to this module's triage queue."
  }
}

run "encrypts_the_attachments_bucket_at_rest" {
  command = apply

  module {
    source = "./modules/request-service"
  }

  variables {
    service_name = "assert"
    stage        = "dev"
  }

  assert {
    condition     = one(one(aws_s3_bucket_server_side_encryption_configuration.attachments.rule).apply_server_side_encryption_by_default).sse_algorithm == "AES256"
    error_message = "Attachments bucket must be encrypted with AES256."
  }
}

run "issues_no_wildcard_iam_permissions" {
  # A compliance gate the platform team can run before anything is deployed --
  # the kind of check that otherwise only fails in a pipeline.
  command = apply

  module {
    source = "./modules/request-service"
  }

  variables {
    service_name = "assert"
    stage        = "dev"
  }

  assert {
    condition = alltrue([
      for s in jsondecode(aws_iam_role_policy.exec.policy).Statement :
      alltrue([for a in flatten([s.Action]) : a != "*" && !endswith(a, ":*")])
    ])
    error_message = "Execution policy grants a wildcard action."
  }

  assert {
    condition = alltrue([
      for s in jsondecode(aws_iam_role_policy.exec.policy).Statement :
      !contains(flatten([s.Resource]), "*")
    ])
    error_message = "Execution policy grants a wildcard resource."
  }
}
