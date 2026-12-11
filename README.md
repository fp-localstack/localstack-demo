# Service Requests (Terraform) — a real app, tested end to end on a laptop

A generic service-request / ticket-submission app: a web page on S3, an API on
API Gateway + Lambda, requests in DynamoDB, a triage queue on SQS. Same three
layers of feedback and same "one break per layer" demo flow as
[`01-terraform-hello-world`](../01-terraform-hello-world), but with a front end
you can open in the browser, and a last-layer failure you can **see** when you
submit a request.

---

## What it provisions

```
  Browser ──► S3 static website (index.html, app.js, styles.css, config.js)
     │
     └──────► API Gateway (REST)  /requests  ──►  Lambda (Node.js 22)
                                                    ├─► DynamoDB  requests table
                                                    └─► SQS       triage queue ──► DLQ
```

| Resource | Purpose |
| --- | --- |
| S3 website bucket | The web app, public-read; `config.js` is generated with the API URL |
| API Gateway + Lambda | `GET /requests` lists the newest 50, `POST /requests` submits one |
| DynamoDB table | Requests, `pk`/`sk` composite key (newest first), PITR enabled |
| SQS queue + DLQ | Every new request is queued for triage; redrive after 5 receives |
| S3 attachments bucket | Versioned, encrypted at rest, 30-day expiry |
| IAM role + inline policy | Lambda execution role, scoped to exactly the resources above |

The backend is the `request-service` module (`modules/request-service`); the
web front end is in `web.tf` + `web/`.

---

## The three layers of feedback

```
  make unit                 ~5s     no cloud at all      terraform test + mock_provider
  make up                   ~70s*   LocalStack           real provider, real API calls
  make integration          ~2s     LocalStack           AWS SDK + HTTP, like the browser
```

**Layer 1 — unit tests (`tests/unit.tftest.hcl`).** Native `terraform test`
with `mock_provider "aws"`. Asserts naming, DLQ wiring, Lambda → table/queue
wiring, website upload and config, encryption, and the "no wildcard IAM"
compliance gate — without any cloud.

**Layer 2 — deploy to LocalStack (`make up`).** The real AWS provider, real
plan, real API calls — pointed at `localhost:4566`. Prints the web app URL.

**Layer 3 — integration tests (`tests/integration.test.ts`).** Reads
`terraform output -json`, asserts infrastructure settings with the AWS SDK,
then uses the app the way the browser does: loads the page from S3, lists
requests, submits one, checks it was stored and queued.

\* *First deploy only.* The AWS provider waits for S3 lifecycle rules and SQS
attributes to "settle" (it does the same against real AWS). Later applies take
seconds.

---

## Running it

```bash
# one-time
make install            # terraform init + npm install

# every iteration
make start              # localstack start -d
make up                 # deploy; prints the web app URL
make open               # open the web app in your browser
make test               # unit + integration
make destroy
```

**Prereqs:** Terraform ≥ 1.7, Node 22, LocalStack (with Docker, for Lambda).

### URLs

```bash
make url
#  Web app:  http://<website-bucket>.s3-website.localhost.localstack.cloud:4566/
#  Fallback: http://localhost:4566/<website-bucket>/index.html
#  API:      http://localhost:4566/_aws/execute-api/<api-id>/v1/requests
```

`*.localhost.localstack.cloud` resolves to `127.0.0.1` through public DNS. If a
corporate network or VPN blocks that, use the fallback URL — same bucket, same
app.

### LocalStack vs real AWS

All LocalStack settings live in `localstack.tfvars` via one variable,
`localstack_endpoint`. When it's null the provider talks to real AWS, and the
web app and API URLs switch to the real S3 website and API Gateway endpoints:

```bash
terraform apply -var-file=localstack.tfvars   # LocalStack
terraform apply                               # real AWS
```

### After restarting LocalStack

LocalStack starts empty; `terraform.tfstate` does not.

```bash
make forget      # drop local state (instant)
make up          # create everything fresh
```

---

## Demo scenarios — one failure per layer

`modules/request-service/main.tf` ships with three deliberate breaks, each
marked `DEMO BREAK n`. Walk through them in order: fail → fix → next layer.

### 1. Unit tests — wildcard IAM resource

**Break.** In `locals.execution_policy`, the `Requests` statement:

```hcl
#Resource = aws_dynamodb_table.requests.arn
Resource = "*"
```

**Fails at.** `make unit` → `run "issues_no_wildcard_iam_permissions"` with
`Execution policy grants a wildcard resource.` Terraform prints the offending
policy JSON in the failure.

**Fix.** Swap the two lines back. `make unit` → 7 passed.

### 2. Deployment — unindexed DynamoDB attribute

**Break.** In `aws_dynamodb_table.requests`, an extra attribute that no key or
index uses:

```hcl
# DEMO BREAK 2 (deploy) -- declared, but not used in any key or index
attribute {
  name = "requesterEmail"
  type = "S"
}
```

**Fails at.** `make up`, with
`all attributes must be indexed. Unused attributes: ["requesterEmail"]`. The
mocked unit tests can't see it; the real provider rejects it during plan,
before anything is created.

**Fix.** Delete the `attribute` block, then `make up`.

### 3. Integration tests — the app can't save requests (visible in the browser)

**Break.** The table's sort key was renamed, but the Lambda still writes `sk`:

```hcl
locals {
  # DEMO BREAK 3 (integration tests) -- revert by swapping these two lines back
  #requests_sort_key = "sk"
  requests_sort_key = "requestId"
}
```

**What it looks like.** Deploy is clean and unit tests pass. `make open`: the
page loads and the request list loads fine (reads only use the partition key).
Fill in the form (or click **Fill sample**) and hit **Submit request** — a red
banner appears:

```
Request could not be submitted
One or more parameter values were invalid: Missing the key requestId in the item
(ValidationException, HTTP 500)
```

**Fails at.** `make integration` → two tests:
- `creates the requests table with the expected key schema` —
  `expected [ 'pk:HASH', 'requestId:RANGE' ] to deeply equal [ 'pk:HASH', 'sk:RANGE' ]`
- `accepts a new request, stores it, and queues it for triage` — the same
  error the browser showed, with `expected 500 to be 201`

**Fix.** Swap the two lines back and `make up` (~15s — the table is replaced),
then `make integration` and submit again in the browser: green banner, the
request appears in the list.

### Demo flow

```bash
make unit                     # ❌ wildcard IAM          → fix scenario 1
make unit                     # ✅
make up                       # ❌ requesterEmail        → fix scenario 2
make up && make open          # ✅ app loads
                              # ❌ submit in browser → red banner
make integration              # ❌ key schema / POST 500 → fix scenario 3
make up && make integration   # ✅ and submit works in the browser
```

To reset for the next run, put all three breaks back in and `make destroy`.

---

## Implementation notes

- **No build step.** The Lambda is a single `src/index.mjs` using the AWS SDK
  v3 that ships with the Node.js runtime; `archive_file` zips it. The front end
  is plain HTML/JS/CSS.
- **The Lambda gets the table name as a string**, not as a reference to the
  table resource. The API Gateway deployment is `create_before_destroy`, and
  Terraform applies that to everything it depends on; with a direct reference,
  fixing break 3 would try to create the replacement table before deleting the
  old one and fail with `Table already exists`.
- **CORS** is handled by the Lambda itself (`ANY /requests` includes the
  browser's `OPTIONS` preflight).

---

## Verified

Walked end to end on Terraform 1.13, AWS provider 5.100, LocalStack 2026.11
(Pro): each break fails at its layer with the message above (break 3 also in a
headless Chromium against the S3 website), each fix turns it green, and
`make destroy` removes all 26 resources.

---

## File map

```
01-terraform-service-requests/
├── main.tf                           entry point — request-service module + API URL
├── web.tf                            S3 static website + generated config.js
├── web/                              index.html, app.js, styles.css
├── variables.tf / outputs.tf         root inputs and outputs
├── providers.tf                      provider, LocalStack-aware via one variable
├── versions.tf                       Terraform + provider constraints
├── localstack.tfvars                 local "stack" config
├── modules/request-service/          the module under test
│   └── src/index.mjs                 the API Lambda
├── tests/unit.tftest.hcl             mock_provider assertions, no cloud
├── tests/integration.test.ts         AWS SDK + HTTP assertions against LocalStack
└── Makefile                          the whole loop
```
