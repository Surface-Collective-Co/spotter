// Spotter relay: lets phones and Claude reach a Spotter Mac that sits on a church network.
//
// The Mac never accepts connections from the internet. It reaches out to this relay and
// asks "anything for me?" (a long poll), answers each request it is handed, and posts the
// answer back. The relay only passes requests along: every check (paired phone keys,
// Claude sign-in, what may move) happens on the Mac.
//
//   Public:  /s/<site>/...                        → that site's Mac, path /...
//            /.well-known/<doc>/s/<site>/...       → that site's Mac, path /.well-known/<doc>/...
//   Mac:     POST /relay/register                  → { site, secret }
//            GET  /relay/next?site=…   (Bearer)    → the next request, or 204 after ~25 s
//            POST /relay/reply?site=…&id=… (Bearer) → the answer to one request
//
// No packages: plain Node. Sites are kept in $DATA_DIR/sites.json (only secret hashes).
// REGISTRATION: once (default: the first Spotter only), closed (nobody new) or open (anyone).

import { createServer } from "node:http";
import { createHash, randomBytes, timingSafeEqual } from "node:crypto";
import { readFileSync, writeFileSync, renameSync, mkdirSync } from "node:fs";
import { join } from "node:path";

const PORT = Number(process.env.PORT || 8080);
const DATA_DIR = process.env.DATA_DIR || "./relay-data";
const PUBLIC_BASE = (process.env.PUBLIC_BASE || "http://127.0.0.1:" + PORT).replace(/\/$/, "");
const POLL_SECONDS = Number(process.env.POLL_SECONDS || 25);
const ANSWER_SECONDS = Number(process.env.ANSWER_SECONDS || 30);
const OFFLINE_AFTER_SECONDS = 45;
const MAX_BODY = 256 * 1024;
const MAX_QUEUE = 64;
const REGISTER_PER_HOUR = 10;
// Who may sign up. "once" (the default): only the first Spotter, so a church's relay serves that church
// alone. Every Spotter on a relay shares its web address, so a stranger's Spotter on yours could put its
// own page there and read your paired phones' keys. "closed": nobody new. "open": anyone (only for a relay
// whose Spotters all trust each other).
const REGISTRATION = (process.env.REGISTRATION || "once").toLowerCase();

const FORWARD_REQUEST_HEADERS = ["content-type", "accept", "authorization", "user-agent", "mcp-protocol-version",
  "mcp-session-id", "last-event-id"];
const FORWARD_RESPONSE_HEADERS = ["content-type", "cache-control", "www-authenticate", "location", "mcp-session-id",
  "mcp-protocol-version"];

// ---------- sites ----------
mkdirSync(DATA_DIR, { recursive: true });
const sitesFile = join(DATA_DIR, "sites.json");
const saved = (() => { try { return JSON.parse(readFileSync(sitesFile, "utf8")); } catch { return {}; } })();
/** site id → { hash, created, waiters: [], queue: [], pending: Map, lastSeen, bucket } */
const sites = new Map(Object.entries(saved).map(([id, s]) => [id, live(s)]));

function live(s) {
  return { hash: s.hash, created: s.created, waiters: [], queue: [], pending: new Map(), lastSeen: 0,
           bucket: { tokens: 120, at: Date.now() } };
}
function persist() {
  const out = {};
  for (const [id, s] of sites) out[id] = { hash: s.hash, created: s.created };
  writeFileSync(sitesFile + ".tmp", JSON.stringify(out, null, 1));
  renameSync(sitesFile + ".tmp", sitesFile);
}
const sha256 = (s) => createHash("sha256").update(s).digest();
const b64url = (buf) => buf.toString("base64").replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");

function authorised(req, site) {
  const s = sites.get(site);
  const m = /^Bearer\s+(.+)$/i.exec(req.headers["authorization"] || "");
  if (!s || !m) return null;
  const given = sha256(m[1].trim());
  const want = Buffer.from(s.hash, "hex");
  return want.length === given.length && timingSafeEqual(want, given) ? s : null;
}

// ---------- helpers ----------
function send(res, status, body, headers = {}) {
  if (res.writableEnded || res.destroyed) return;
  const data = Buffer.isBuffer(body) ? body : Buffer.from(typeof body === "string" ? body : JSON.stringify(body));
  const type = headers["content-type"] || (typeof body === "string" ? "text/plain; charset=utf-8" : "application/json");
  res.writeHead(status, { "cache-control": "no-store", ...headers, "content-type": type, "content-length": data.length,
    "x-content-type-options": "nosniff", "referrer-policy": "no-referrer",
    // No other web page may show Spotter inside itself (and trick someone into tapping its buttons).
    "x-frame-options": "DENY", "content-security-policy": "frame-ancestors 'none'" });
  res.end(data);
}
function readBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = []; let size = 0;
    req.on("data", (c) => { size += c.length; if (size > MAX_BODY) { reject(new Error("too large")); req.destroy(); } else chunks.push(c); });
    req.on("end", () => resolve(Buffer.concat(chunks)));
    req.on("error", reject);
  });
}
function clientIP(req) {
  return req.headers["cf-connecting-ip"] || (req.headers["x-forwarded-for"] || "").split(",")[0].trim() || req.socket.remoteAddress;
}
function takeToken(bucket, perSecond, burst) {
  const now = Date.now();
  bucket.tokens = Math.min(burst, bucket.tokens + (now - bucket.at) / 1000 * perSecond);
  bucket.at = now;
  if (bucket.tokens < 1) return false;
  bucket.tokens -= 1; return true;
}
const registrations = new Map(); // ip → [timestamps]

const offlinePage = `<!DOCTYPE html><html><head><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Spotter</title></head><body style="font:17px -apple-system,system-ui,sans-serif;background:#0e1013;color:#eef0f3;padding:24px">
<h1 style="font-size:22px">Spotter isn't connected</h1><p style="color:#98a0ab">The Spotter Mac at church isn't reachable right now.
It may be asleep, turned off, or offline. Try again once it's running.</p></body></html>`;

// ---------- the Mac's side ----------
function deliver(s, item) {
  while (s.waiters.length) {
    const w = s.waiters.shift();
    clearTimeout(w.timer);
    if (!w.res.writableEnded && !w.res.destroyed) { send(w.res, 200, item.wire); return true; }
  }
  return false;
}

async function handleRelay(req, res, url) {
  const site = url.searchParams.get("site") || "";
  if (url.pathname === "/relay/health") return send(res, 200, { ok: true });
  if (url.pathname === "/relay/register" && req.method === "POST") {
    if (REGISTRATION === "closed" || (REGISTRATION !== "open" && sites.size > 0)) {
      return send(res, 403, { ok: false, error: "this relay isn't taking new Spotters" });
    }
    const ip = clientIP(req), now = Date.now();
    const recent = (registrations.get(ip) || []).filter((t) => now - t < 3600_000);
    if (recent.length >= REGISTER_PER_HOUR) return send(res, 429, { ok: false, error: "too many registrations" });
    recent.push(now); registrations.set(ip, recent);
    const id = randomBytes(8).toString("hex");
    const secret = b64url(randomBytes(32));
    sites.set(id, live({ hash: sha256(secret).toString("hex"), created: new Date().toISOString() }));
    persist();
    return send(res, 200, { ok: true, site: id, secret, base: `${PUBLIC_BASE}/s/${id}` });
  }
  const s = authorised(req, site);
  if (!s) return send(res, 401, { ok: false, error: "unknown site or wrong secret" });
  s.lastSeen = Date.now();
  if (url.pathname === "/relay/next" && req.method === "GET") {
    const item = s.queue.shift();
    if (item) return send(res, 200, item.wire);
    const waiter = { res, timer: null };
    waiter.timer = setTimeout(() => {
      s.waiters = s.waiters.filter((w) => w !== waiter);
      if (!res.writableEnded) { res.writeHead(204, { "cache-control": "no-store" }); res.end(); }
    }, POLL_SECONDS * 1000);
    res.on("close", () => { clearTimeout(waiter.timer); s.waiters = s.waiters.filter((w) => w !== waiter); });
    s.waiters.push(waiter);
    return;
  }
  if (url.pathname === "/relay/reply" && req.method === "POST") {
    const id = url.searchParams.get("id") || "";
    const pending = s.pending.get(id);
    let answer;
    try { answer = JSON.parse((await readBody(req)).toString("utf8")); } catch { return send(res, 400, { ok: false }); }
    if (!pending) return send(res, 200, { ok: true, late: true });
    s.pending.delete(id);
    clearTimeout(pending.timer);
    const headers = {};
    for (const [k, v] of Object.entries(answer.headers || {})) {
      if (FORWARD_RESPONSE_HEADERS.includes(k.toLowerCase()) && typeof v === "string") headers[k.toLowerCase()] = v;
    }
    const status = Number.isInteger(answer.status) && answer.status >= 200 && answer.status < 600 ? answer.status : 502;
    send(pending.res, status, Buffer.from(answer.body || "", "base64"), headers);
    return send(res, 200, { ok: true });
  }
  return send(res, 404, { ok: false });
}

// ---------- the public side ----------
async function forward(req, res, site, path, query) {
  const s = sites.get(site);
  if (!s) return send(res, 404, "Not found");
  if (Date.now() - s.lastSeen > OFFLINE_AFTER_SECONDS * 1000) {
    const wantsJSON = (req.headers.accept || "").includes("json") || req.method !== "GET" || path.startsWith("/.well-known") || path.startsWith("/api");
    return wantsJSON ? send(res, 503, { ok: false, error: "The Spotter Mac isn't connected right now." })
                     : send(res, 503, offlinePage, { "content-type": "text/html; charset=utf-8" });
  }
  if (!takeToken(s.bucket, 60, 120)) return send(res, 429, { ok: false, error: "slow down" });
  if (s.queue.length >= MAX_QUEUE) return send(res, 503, { ok: false, error: "Spotter is busy" });
  let body;
  try { body = await readBody(req); } catch { return send(res, 413, { ok: false, error: "too large" }); }
  const headers = {};
  for (const h of FORWARD_REQUEST_HEADERS) if (req.headers[h]) headers[h] = String(req.headers[h]);
  const id = b64url(randomBytes(12));
  const item = { id, wire: { id, method: req.method, path, query, headers, body: body.toString("base64") } };
  const timer = setTimeout(() => {
    s.pending.delete(id);
    s.queue = s.queue.filter((q) => q !== item);
    send(res, 504, { ok: false, error: "Spotter didn't answer in time." });
  }, ANSWER_SECONDS * 1000);
  s.pending.set(id, { res, timer });
  res.on("close", () => { if (s.pending.get(id)?.res === res && !res.writableEnded) { clearTimeout(timer); s.pending.delete(id); } });
  if (!deliver(s, item)) s.queue.push(item);
}

const server = createServer(async (req, res) => {
  try {
    const url = new URL(req.url, "http://relay");
    if (url.pathname.startsWith("/relay/")) return await handleRelay(req, res, url);
    const query = url.search.startsWith("?") ? url.search.slice(1) : "";
    let m = /^\/s\/([a-z0-9]{16})(\/.*)?$/.exec(url.pathname);
    if (m) {
      // Relative links on the phone page need the trailing slash.
      if (!m[2]) return send(res, 301, "", { location: `/s/${m[1]}/` + (url.search || "") });
      return await forward(req, res, m[1], m[2], query);
    }
    m = /^\/\.well-known\/([a-z-]+)\/s\/([a-z0-9]{16})(\/.*)?$/.exec(url.pathname);
    if (m) return await forward(req, res, m[2], `/.well-known/${m[1]}${m[3] || ""}`, query);
    return send(res, 404, "Not found");
  } catch (e) {
    send(res, 500, { ok: false, error: "relay error" });
  }
});
server.requestTimeout = 0;
server.headersTimeout = 20_000;
server.keepAliveTimeout = 65_000;
server.listen(PORT, () => console.log(`Spotter relay on :${PORT}, ${sites.size} site(s), public ${PUBLIC_BASE}`));
for (const sig of ["SIGTERM", "SIGINT"]) process.on(sig, () => server.close(() => process.exit(0)) && setTimeout(() => process.exit(0), 2000));
