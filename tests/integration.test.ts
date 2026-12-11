/**
 * Integration tests -- real AWS API calls (and real HTTP calls to the app)
 * against LocalStack.
 *
 * Prerequisite: the stack is deployed locally.
 *
 *   make start
 *   make up
 *   make integration
 *
 * The first block asserts infrastructure settings with the AWS SDK. The second
 * block uses the app the way the browser does: load the page from S3, list
 * requests, submit one. These are the checks that otherwise only run after a
 * pipeline has deployed to a shared AWS account.
 */
import { DynamoDBClient, DescribeTableCommand } from "@aws-sdk/client-dynamodb";
import {
    GetBucketEncryptionCommand,
    GetBucketVersioningCommand,
    HeadBucketCommand,
    S3Client,
} from "@aws-sdk/client-s3";
import {
    GetQueueAttributesCommand,
    PurgeQueueCommand,
    ReceiveMessageCommand,
    SQSClient,
} from "@aws-sdk/client-sqs";
import { execFileSync } from "node:child_process";
import { beforeAll, describe, expect, it } from "vitest";

const endpoint = process.env.AWS_ENDPOINT_URL ?? "http://localhost:4566";
const region = process.env.AWS_REGION ?? "us-east-1";
const credentials = { accessKeyId: "test", secretAccessKey: "test" };

const s3 = new S3Client({ endpoint, region, credentials, forcePathStyle: true });
const ddb = new DynamoDBClient({ endpoint, region, credentials });
const sqs = new SQSClient({ endpoint, region, credentials });

interface StackOutputs {
    websiteBucketName: string;
    apiUrl: string;
    attachmentsBucketName: string;
    requestsTableName: string;
    triageQueueUrl: string;
    deadLetterQueueUrl: string;
}

let out: StackOutputs;

beforeAll(() => {
    // Read the live Terraform outputs rather than hard-coding names.
    const raw = execFileSync("terraform", ["output", "-json"], { encoding: "utf-8" });
    const tf = JSON.parse(raw) as Record<string, { value: string }>;
    if (!tf.api_url) {
        throw new Error("No Terraform outputs found -- run `make up` first.");
    }
    out = {
        websiteBucketName: tf.website_bucket_name.value,
        apiUrl: tf.api_url.value.replace(/\/$/, ""),
        attachmentsBucketName: tf.attachments_bucket_name.value,
        requestsTableName: tf.requests_table_name.value,
        triageQueueUrl: tf.triage_queue_url.value,
        deadLetterQueueUrl: tf.dead_letter_queue_url.value,
    };
}, 60_000);

describe("deployed infrastructure", () => {
    it("creates the attachments bucket, versioned and encrypted", async () => {
        await expect(
            s3.send(new HeadBucketCommand({ Bucket: out.attachmentsBucketName })),
        ).resolves.toBeDefined();

        const ver = await s3.send(
            new GetBucketVersioningCommand({ Bucket: out.attachmentsBucketName }),
        );
        expect(ver.Status).toBe("Enabled");

        const enc = await s3.send(
            new GetBucketEncryptionCommand({ Bucket: out.attachmentsBucketName }),
        );
        const rule = enc.ServerSideEncryptionConfiguration?.Rules?.[0];
        expect(rule?.ApplyServerSideEncryptionByDefault?.SSEAlgorithm).toBe("AES256");
    });

    it("creates the requests table with the expected key schema", async () => {
        const res = await ddb.send(
            new DescribeTableCommand({ TableName: out.requestsTableName }),
        );
        const keys = res.Table?.KeySchema?.map((k) => `${k.AttributeName}:${k.KeyType}`);
        expect(keys).toEqual(["pk:HASH", "sk:RANGE"]);
        expect(res.Table?.BillingModeSummary?.BillingMode).toBe("PAY_PER_REQUEST");
    });

    it("wires the triage queue to a dead-letter queue", async () => {
        const res = await sqs.send(
            new GetQueueAttributesCommand({
                QueueUrl: out.triageQueueUrl,
                AttributeNames: ["RedrivePolicy", "VisibilityTimeout"],
            }),
        );
        const redrive = JSON.parse(res.Attributes!.RedrivePolicy!);
        expect(redrive.maxReceiveCount).toBe(5);
        expect(res.Attributes?.VisibilityTimeout).toBe("60");
    });
});

describe("the app, used the way the browser uses it", () => {
    it("serves the web page from the S3 website bucket", async () => {
        const res = await fetch(`${endpoint}/${out.websiteBucketName}/index.html`);
        expect(res.status).toBe(200);
        expect(res.headers.get("content-type")).toContain("text/html");
        expect(await res.text()).toContain("Service Requests");

        const cfg = await (await fetch(`${endpoint}/${out.websiteBucketName}/config.js`)).text();
        expect(cfg).toContain(out.apiUrl);
    });

    it("lists requests through the API", async () => {
        const res = await fetch(`${out.apiUrl}/requests`);
        expect(res.status).toBe(200);
        expect(Array.isArray(await res.json())).toBe(true);
    }, 60_000); // first call cold-starts the Lambda

    it("rejects an incomplete request with a helpful 400", async () => {
        const res = await fetch(`${out.apiUrl}/requests`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({ requester: "Test" }),
        });
        expect(res.status).toBe(400);
        expect((await res.json()).error).toMatch(/email/i);
    }, 30_000);

    it("accepts a new request, stores it, and queues it for triage", async () => {
        await sqs.send(new PurgeQueueCommand({ QueueUrl: out.triageQueueUrl })).catch(() => {});

        const subject = `Integration test ${Date.now()}`;
        const res = await fetch(`${out.apiUrl}/requests`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({
                requester: "Integration Test",
                email: "it@example.com",
                category: "IT",
                priority: "Low",
                subject,
                description: "Created by tests/integration.test.ts",
            }),
        });
        const body = await res.json();
        // On failure, show what the browser would show.
        expect(res.status, `POST /requests failed: ${JSON.stringify(body)}`).toBe(201);
        expect(body.id).toMatch(/^SR-/);

        // ...it shows up in the list
        const list = (await (await fetch(`${out.apiUrl}/requests`)).json()) as { subject: string }[];
        expect(list.map((r) => r.subject)).toContain(subject);

        // ...and a triage message was published
        const msgs = await sqs.send(
            new ReceiveMessageCommand({
                QueueUrl: out.triageQueueUrl,
                MaxNumberOfMessages: 10,
                WaitTimeSeconds: 2,
            }),
        );
        const subjects = (msgs.Messages ?? []).map((m) => JSON.parse(m.Body!).request.subject);
        expect(subjects).toContain(subject);
    }, 60_000);
});
