SHELL := /bin/bash
VARS  := -var-file=localstack.tfvars

# Credentials and region for LocalStack. Endpoints are pinned in
# localstack.tfvars, so we call `terraform` directly rather than the tflocal
# wrapper -- nothing generates override files at runtime and every run is
# identical. AWS_ENDPOINT_URL is used by the integration tests' AWS SDK clients.
export AWS_ENDPOINT_URL := http://localhost:4566
export AWS_ACCESS_KEY_ID := test
export AWS_SECRET_ACCESS_KEY := test
export AWS_REGION := us-east-1
export TF_IN_AUTOMATION := 1

.PHONY: help install start stop init up preview destroy test unit integration url open clean reset forget

help:
	@echo "Service Requests -- Terraform infrastructure testing sample"
	@echo ""
	@echo "  make install     terraform init + npm install"
	@echo "  make start       Start LocalStack in the background"
	@echo "  make up          Deploy to LocalStack"
	@echo "  make open        Open the web app in your browser"
	@echo "  make url         Print the web app and API URLs"
	@echo "  make preview     Plan against LocalStack"
	@echo "  make unit        Run the mocked-provider unit tests (no cloud needed)"
	@echo "  make integration Run the integration tests against the deployed stack"
	@echo "  make test        Run both test suites"
	@echo "  make destroy     Tear the stack down"
	@echo "  make forget      Drop local state only (after a LocalStack restart)"
	@echo "  make reset       Destroy, drop local state, and start clean"
	@echo "  make stop        Stop LocalStack"

install: init
	npm install

start:
	localstack start -d
	localstack wait -t 60

stop:
	localstack stop

init:
	@terraform init -input=false >/dev/null && echo "terraform initialised"

preview: init
	terraform plan $(VARS)

# terraform refreshes state on every plan/apply, so after a LocalStack restart
# it notices the resources are gone and simply recreates them.
up: init
	terraform apply $(VARS) -auto-approve
	@echo ""
	@echo "Web app: $$(terraform output -raw website_url)"

url:
	@echo "Web app:  $$(terraform output -raw website_url)"
	@echo "Fallback: $$(terraform output -raw website_url_path_style)"
	@echo "API:      $$(terraform output -raw api_url)/requests"

open:
	open "$$(terraform output -raw website_url)"

destroy:
	terraform destroy $(VARS) -auto-approve

unit: init
	terraform test -filter=tests/unit.tftest.hcl

integration:
	npx vitest run tests/integration.test.ts

test: unit integration

reset:
	-terraform destroy $(VARS) -auto-approve
	rm -f terraform.tfstate terraform.tfstate.backup
	@echo "reset complete -- next 'make up' starts from scratch"

# LocalStack starts empty on every restart; terraform.tfstate does not. `make up`
# heals that on its own, but the AWS provider spends a minute or two confirming
# each resource is really gone. Dropping the state is instant.
forget:
	rm -f terraform.tfstate terraform.tfstate.backup
	@echo "state dropped -- next 'make up' creates everything fresh"

clean:
	rm -rf node_modules .terraform modules/request-service/.build
