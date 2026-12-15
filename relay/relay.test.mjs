// node --test relay/relay.test.mjs   — starts the relay on a spare port and plays the Mac's part.
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const PORT = 20000 + Math.floor(Math.random() * 20000);
const R = `http://127.0.0.1:${PORT}`;
let proc;

before(async () => {
  proc = spawn(process.execPath, [join(here, "relay.mjs")], {
    env: { ...process.env, PORT: String(PORT), DATA_DIR: mkdtempSync(join(tmpdir(), "relay-")), PUBLIC_BASE: "https://relay.test",
           REGISTRATION: "open", POLL_SECONDS: "1", ANSWER_SECONDS: "2" },
    stdio: "ignore",
  });
  for (let i = 0; i < 50; i++) {
    try { if ((await fetch(R + "/relay/health")).ok) return; } catch {}
    await new Promise((r) => setTimeout(r, 100));
  }
  throw new Error("relay didn't start");
});
after(() => proc?.kill());

async function register() {
  const r = await fetch(R + "/relay/register", { method: "POST" });
  assert.equal(r.status, 200);
  return r.json();
}

/** Plays the Mac: answers one request with `answer(wire)`. */
async function macAnswersOnce(site, secret, answer) {
  for (;;) {
    const r = await fetch(`${R}/relay/next?site=${site}`, { headers: { authorization: "Bearer " + secret } });
    if (r.status === 204) continue;
    const wire = await r.json();
    const out = answer(wire);
    await fetch(`${R}/relay/reply?site=${site}&id=${wire.id}`, {
      method: "POST", headers: { authorization: "Bearer " + secret, "content-type": "application/json" },
      body: JSON.stringify({ status: out.status, headers: out.headers, body: Buffer.from(out.body).toString("base64") }),
    });
    return wire;
  }
}

test("registers a site with its public address", async () => {
  const s = await register();
  assert.match(s.site, /^[a-f0-9]{16}$/);
  assert.equal(s.base, "https://relay.test/s/" + s.site);
  assert.ok(s.secret.length >= 40);
});

test("passes a request to the Mac and its answer back", async () => {
  const { site, secret } = await register();
  // A poll so the site counts as online.
  await fetch(`${R}/relay/next?site=${site}`, { headers: { authorization: "Bearer " + secret } });
  const mac = macAnswersOnce(site, secret, () => ({ status: 401, headers: { "www-authenticate": "Bearer x", "set-cookie": "no=1" }, body: "hello" }));
  const r = await fetch(`${R}/s/${site}/mcp?a=1`, { method: "POST", headers: { "content-type": "application/json", authorization: "Bearer t", "x-spotter-public-base": "https://evil" }, body: "{}" });
  const wire = await mac;
  assert.equal(wire.method, "POST");
  assert.equal(wire.path, "/mcp");
  assert.equal(wire.query, "a=1");
  assert.equal(wire.headers.authorization, "Bearer t");
  assert.equal(wire.headers["x-spotter-public-base"], undefined, "internet can't set Spotter's own headers");
  assert.equal(Buffer.from(wire.body, "base64").toString(), "{}");
  assert.equal(r.status, 401);
  assert.equal(r.headers.get("www-authenticate"), "Bearer x");
  assert.equal(r.headers.get("set-cookie"), null, "only known headers come back");
  assert.equal(await r.text(), "hello");
});

test("maps well-known sign-in addresses to the site", async () => {
  const { site, secret } = await register();
  await fetch(`${R}/relay/next?site=${site}`, { headers: { authorization: "Bearer " + secret } });
  const mac = macAnswersOnce(site, secret, () => ({ status: 200, headers: { "content-type": "application/json" }, body: "{}" }));
  const r = await fetch(`${R}/.well-known/oauth-protected-resource/s/${site}/mcp`);
  assert.equal((await mac).path, "/.well-known/oauth-protected-resource/mcp");
  assert.equal(r.status, 200);
});

test("adds the slash the phone page needs", async () => {
  const { site } = await register();
  const r = await fetch(`${R}/s/${site}`, { redirect: "manual" });
  assert.equal(r.status, 301);
  assert.equal(r.headers.get("location"), `/s/${site}/`);
});

test("refuses wrong secrets and says when the Mac is offline", async () => {
  const { site } = await register();
  assert.equal((await fetch(`${R}/relay/next?site=${site}`, { headers: { authorization: "Bearer wrong" } })).status, 401);
  const r = await fetch(`${R}/s/${site}/api/state`);
  assert.equal(r.status, 503);
  const page = await fetch(`${R}/s/${site}/`, { headers: { accept: "text/html" } });
  assert.match(await page.text(), /isn't connected/);
  assert.equal((await fetch(`${R}/s/0000000000000000/`)).status, 404);
});

test("gives up when the Mac doesn't answer", async () => {
  const { site, secret } = await register();
  await fetch(`${R}/relay/next?site=${site}`, { headers: { authorization: "Bearer " + secret } });
  const r = await fetch(`${R}/s/${site}/api/state`);
  assert.equal(r.status, 504);
});

async function startRelay(env) {
  const port = 20000 + Math.floor(Math.random() * 20000);
  const p = spawn(process.execPath, [join(here, "relay.mjs")], {
    env: { ...process.env, PORT: String(port), DATA_DIR: mkdtempSync(join(tmpdir(), "relay-")), ...env },
    stdio: "ignore",
  });
  for (let i = 0; i < 50; i++) {
    try { if ((await fetch(`http://127.0.0.1:${port}/relay/health`)).ok) break; } catch {}
    await new Promise((r) => setTimeout(r, 100));
  }
  return { url: `http://127.0.0.1:${port}`, stop: () => p.kill() };
}

test("a closed relay takes no new Spotters", async () => {
  const relay = await startRelay({ REGISTRATION: "closed" });
  try {
    assert.equal((await fetch(relay.url + "/relay/register", { method: "POST" })).status, 403);
  } finally { relay.stop(); }
});

test("by default a relay takes only its first Spotter", async () => {
  const relay = await startRelay({});
  try {
    assert.equal((await fetch(relay.url + "/relay/register", { method: "POST" })).status, 200);
    assert.equal((await fetch(relay.url + "/relay/register", { method: "POST" })).status, 403);
  } finally { relay.stop(); }
});

test("no other web page may frame what the relay serves", async () => {
  const r = await fetch(R + "/relay/health");
  assert.equal(r.headers.get("x-frame-options"), "DENY");
  assert.equal(r.headers.get("content-security-policy"), "frame-ancestors 'none'");
});
