// Public media gateway for Mastodon's Railway bucket.
//
// Mastodon hands browsers and every federated peer a plain
// `https://${S3_ALIAS_HOST}/<key>` URL and expects that key to be world
// readable. Railway's managed object storage implements neither anonymous read
// nor PutBucketPolicy (501), so this service is the public half: it accepts
// GET/HEAD for keys under Mastodon's public attachment prefixes, signs the
// request to the bucket with SigV4, and streams the object back.
//
// Nothing else reaches the bucket — no writes, no listings, no query string
// forwarded, and in particular no `backups/`, which is where a user's full
// account archive lands. Mastodon serves those itself through a one-hour
// presigned URL against the bucket endpoint, so they never come through here.

const http = require("node:http");
const crypto = require("node:crypto");
const { Readable } = require("node:stream");

const endpoint = stripScheme(required("S3_ENDPOINT"));
const bucket = required("S3_BUCKET");
const accessKeyId = required("S3_ACCESS_KEY_ID");
const secretAccessKey = required("S3_SECRET_ACCESS_KEY");
const region = process.env.S3_REGION || "us-east-1";
const port = Number(process.env.PORT || 3000);
// Every Paperclip attachment class Mastodon means to be public. Remote media is
// stored under `cache/<class>/…`, hence the bare `cache/` entry.
const publicPrefixes = (
  process.env.PUBLIC_PREFIXES ||
  "media_attachments/,accounts/,custom_emojis/,preview_cards/,site_uploads/,cache/"
)
  .split(",")
  .map((prefix) => prefix.trim())
  .filter(Boolean);
// Mastodon writes every attachment with an immutable, content-addressed path.
const cacheControl =
  process.env.CACHE_CONTROL || "public, max-age=315576000, immutable";

function required(name) {
  const value = process.env[name];
  if (!value) {
    console.error(`Missing required environment variable ${name}`);
    process.exit(1);
  }
  return value;
}

function stripScheme(value) {
  return value.replace(/^https?:\/\//, "").replace(/\/+$/, "");
}

const hmac = (key, data) => crypto.createHmac("sha256", key).update(data).digest();
const sha256 = (data) => crypto.createHash("sha256").update(data).digest("hex");

// Every path segment is encoded, but `/` stays a separator: S3 canonicalises
// the URI segment by segment.
const encodeKey = (key) => key.split("/").map(encodeURIComponent).join("/");

function signedHeaders(method, canonicalUri) {
  const now = new Date();
  const amzDate = now.toISOString().replace(/[:-]|\.\d{3}/g, "");
  const dateStamp = amzDate.slice(0, 8);
  const payloadHash = sha256("");
  const canonicalHeaders =
    `host:${endpoint}\n` +
    `x-amz-content-sha256:${payloadHash}\n` +
    `x-amz-date:${amzDate}\n`;
  const signed = "host;x-amz-content-sha256;x-amz-date";
  const canonicalRequest = [
    method,
    canonicalUri,
    "",
    canonicalHeaders,
    signed,
    payloadHash,
  ].join("\n");
  const scope = `${dateStamp}/${region}/s3/aws4_request`;
  const stringToSign = [
    "AWS4-HMAC-SHA256",
    amzDate,
    scope,
    sha256(canonicalRequest),
  ].join("\n");
  const signingKey = hmac(
    hmac(hmac(hmac(`AWS4${secretAccessKey}`, dateStamp), region), "s3"),
    "aws4_request",
  );
  const signature = crypto
    .createHmac("sha256", signingKey)
    .update(stringToSign)
    .digest("hex");

  return {
    host: endpoint,
    "x-amz-content-sha256": payloadHash,
    "x-amz-date": amzDate,
    authorization:
      `AWS4-HMAC-SHA256 Credential=${accessKeyId}/${scope}, ` +
      `SignedHeaders=${signed}, Signature=${signature}`,
  };
}

// Anything that is not a plain, non-traversing key under one of the public
// prefixes is refused before a request is ever signed.
function parseKey(url) {
  const key = decodeURIComponent(url.split("?")[0].replace(/^\/+/, ""));
  if (!publicPrefixes.some((prefix) => key.startsWith(prefix))) return null;
  if (key.endsWith("/")) return null;
  if (key.split("/").some((segment) => segment === "" || segment === "." || segment === "..")) {
    return null;
  }
  if (/[\x00-\x1f\x7f]/.test(key)) return null;
  return key;
}

const passThrough = [
  "content-type",
  "content-length",
  "content-disposition",
  "content-encoding",
  "etag",
  "last-modified",
  "accept-ranges",
  "content-range",
];

const server = http.createServer(async (req, res) => {
  const path = req.url.split("?")[0];

  if (path === "/healthz") {
    res.writeHead(200, { "content-type": "application/json" });
    res.end('{"status":"ok"}');
    return;
  }

  if (req.method !== "GET" && req.method !== "HEAD") {
    res.writeHead(405, { allow: "GET, HEAD" }).end();
    return;
  }

  const key = parseKey(req.url);
  if (!key) {
    res.writeHead(404).end();
    return;
  }

  const canonicalUri = `/${encodeKey(bucket)}/${encodeKey(key)}`;
  const upstream = `https://${endpoint}${canonicalUri}`;

  try {
    const headers = signedHeaders(req.method, canonicalUri);
    if (req.headers.range) headers.range = req.headers.range;
    const response = await fetch(upstream, { method: req.method, headers });

    if (!response.ok && response.status !== 206) {
      res.writeHead(response.status === 404 ? 404 : 502).end();
      return;
    }

    const out = {
      "cache-control": cacheControl,
      "x-content-type-options": "nosniff",
      // Media is embedded by other Mastodon servers and by every client app, so
      // it has to be readable cross-origin. Everything served here is public by
      // definition and no credential is ever accepted.
      "access-control-allow-origin": "*",
    };
    for (const name of passThrough) {
      const value = response.headers.get(name);
      if (value) out[name] = value;
    }

    res.writeHead(response.status, out);
    if (req.method === "HEAD" || !response.body) {
      res.end();
      return;
    }
    Readable.fromWeb(response.body).pipe(res);
  } catch (error) {
    console.error(`Failed to serve ${key}:`, error);
    if (!res.headersSent) res.writeHead(502);
    res.end();
  }
});

// Railway's edge pools connections; a server that closes them first turns into
// intermittent 502s on the pages that embed this media.
server.keepAliveTimeout = 65000;
server.headersTimeout = 70000;

server.listen(port, "::", () => {
  console.log(`Mastodon media gateway listening on :${port}`);
  console.log(`Serving ${publicPrefixes.join(", ")} from ${bucket} at ${endpoint}`);
});

for (const signal of ["SIGTERM", "SIGINT"]) {
  process.on(signal, () => server.close(() => process.exit(0)));
}
