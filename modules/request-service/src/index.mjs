/**
 * Service-request API -- a single Lambda behind API Gateway (proxy integration).
 *
 *   GET  /requests   newest 50 requests
 *   POST /requests   submit a new request -> stored in DynamoDB, queued for triage
 *
 * Uses the AWS SDK v3 that ships with the Lambda Node.js runtime, so there is
 * nothing to bundle. On LocalStack the SDK picks up AWS_ENDPOINT_URL, which
 * LocalStack injects into every function -- the code has no idea where it runs.
 */
import { DynamoDBClient, PutItemCommand, QueryCommand } from "@aws-sdk/client-dynamodb";
import { SQSClient, SendMessageCommand } from "@aws-sdk/client-sqs";

const ddb = new DynamoDBClient({});
const sqs = new SQSClient({});

const TABLE = process.env.REQUESTS_TABLE;
const QUEUE_URL = process.env.TRIAGE_QUEUE_URL;
const PARTITION = "REQUEST";

const CATEGORIES = ["IT", "Facilities", "Access", "HR", "Other"];
const PRIORITIES = ["Low", "Medium", "High", "Urgent"];

const CORS = {
    "Access-Control-Allow-Origin": "*",
    "Access-Control-Allow-Headers": "Content-Type",
    "Access-Control-Allow-Methods": "GET,POST,OPTIONS",
};

const reply = (statusCode, body) => ({
    statusCode,
    headers: { "Content-Type": "application/json", ...CORS },
    body: JSON.stringify(body),
});

export const handler = async (event) => {
    const method = event.httpMethod ?? event.requestContext?.http?.method;
    try {
        if (method === "OPTIONS") return { statusCode: 204, headers: CORS, body: "" };
        if (method === "GET") return reply(200, await listRequests());
        if (method === "POST") return await createRequest(event);
        return reply(405, { error: `Method ${method} not allowed` });
    } catch (err) {
        console.error(err);
        return reply(500, { error: err.message ?? String(err), code: err.name });
    }
};

async function listRequests() {
    const res = await ddb.send(
        new QueryCommand({
            TableName: TABLE,
            KeyConditionExpression: "pk = :p",
            ExpressionAttributeValues: { ":p": { S: PARTITION } },
            ScanIndexForward: false, // newest first
            Limit: 50,
        }),
    );
    return (res.Items ?? []).map((i) => ({
        id: i.id.S,
        createdAt: i.createdAt.S,
        requester: i.requester.S,
        email: i.email.S,
        category: i.category.S,
        priority: i.priority.S,
        subject: i.subject.S,
        description: i.description?.S ?? "",
        status: i.status.S,
    }));
}

async function createRequest(event) {
    let input;
    try {
        const raw = event.isBase64Encoded
            ? Buffer.from(event.body ?? "", "base64").toString("utf-8")
            : event.body ?? "";
        input = JSON.parse(raw || "{}");
    } catch {
        return reply(400, { error: "Request body must be valid JSON." });
    }

    const problems = validate(input);
    if (problems.length) return reply(400, { error: problems.join(" ") });

    const createdAt = new Date().toISOString();
    const id = `SR-${Date.now().toString(36).toUpperCase()}${Math.floor(Math.random() * 36 ** 2)
        .toString(36)
        .toUpperCase()
        .padStart(2, "0")}`;

    const request = {
        id,
        createdAt,
        requester: input.requester.trim(),
        email: input.email.trim(),
        category: input.category,
        priority: input.priority,
        subject: input.subject.trim(),
        description: (input.description ?? "").trim(),
        status: "Open",
    };

    // Key attributes are "pk" and "sk". If the table's key schema names them
    // differently, DynamoDB rejects the write -- reads still work.
    await ddb.send(
        new PutItemCommand({
            TableName: TABLE,
            Item: {
                pk: { S: PARTITION },
                sk: { S: `${createdAt}#${id}` },
                ...Object.fromEntries(Object.entries(request).map(([k, v]) => [k, { S: v }])),
            },
        }),
    );

    await sqs.send(
        new SendMessageCommand({
            QueueUrl: QUEUE_URL,
            MessageBody: JSON.stringify({ type: "request.created", request }),
        }),
    );

    return reply(201, request);
}

function validate(i) {
    const out = [];
    const str = (v) => typeof v === "string" && v.trim().length > 0;
    if (!str(i.requester)) out.push("Requester name is required.");
    if (!str(i.email) || !/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(i.email.trim()))
        out.push("A valid email is required.");
    if (!CATEGORIES.includes(i.category)) out.push(`Category must be one of ${CATEGORIES.join(", ")}.`);
    if (!PRIORITIES.includes(i.priority)) out.push(`Priority must be one of ${PRIORITIES.join(", ")}.`);
    if (!str(i.subject)) out.push("Subject is required.");
    if (str(i.subject) && i.subject.length > 120) out.push("Subject must be 120 characters or fewer.");
    return out;
}
