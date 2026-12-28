// Runs the real Worker locally (wrangler dev) against a fake MyInstants and checks what matters:
// the token stays here, repeated and look-alike searches cost one request, the hourly budget holds,
// a stale answer stands in when MyInstants can't be asked, and the daily job keeps Browse ready.
import { spawn } from "node:child_process";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { startFakeUpstream } from "./fake-upstream.mjs";

const UP = 8799;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
let failed = 0;
async function test(name, fn) {
  try { await fn(); console.log("ok   ", name); } catch (e) { failed++; console.log("FAIL ", name, "\n     ", e.message); }
}

async function withWorker(port, vars, fn) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "eb-proxy-test-"));
  const args = ["wrangler", "dev", "--port", String(port), "--persist-to", dir, "--test-scheduled",
    "--var", `UPSTREAM:http://127.0.0.1:${UP}`, "--var", "MYINSTANTS_TOKEN:test-token"];
  for (const [k, v] of Object.entries(vars)) args.push("--var", `${k}:${v}`);
  const child = spawn("npx", args, { stdio: ["ignore", "pipe", "pipe"], cwd: path.resolve(import.meta.dirname, "..") });
  let log = "";
  child.stdout.on("data", (d) => (log += d));
  child.stderr.on("data", (d) => (log += d));
  const base = `http://127.0.0.1:${port}`;
  try {
    for (let i = 0; i < 120; i++) {
      try { const r = await fetch(`${base}/nothing`); if (r.status === 404) break; } catch {}
      await sleep(500);
      if (i === 119) throw new Error("the Worker did not start:\n" + log.slice(-2000));
    }
    await fn(base);
  } finally {
    child.kill("SIGTERM");
    await sleep(500);
    fs.rmSync(dir, { recursive: true, force: true });
  }
}

const { state, server } = await startFakeUpstream(UP);
const get = (url) => fetch(url).then(async (r) => ({ status: r.status, cache: r.headers.get("x-eb-cache"), retry: r.headers.get("retry-after"), text: await r.text() }));

await withWorker(8788, { BUDGET_PER_HOUR: "30", WARM_SOUNDS: "40", NO_RATE_LIMIT: "1" }, async (base) => {
  await test("rejects what is not a search", async () => {
    assert.equal((await get(`${base}/v1/instants?page=0`)).status, 400);
    assert.equal((await get(`${base}/v1/instants?page=abc`)).status, 400);
    assert.equal((await get(`${base}/v1/instants?page=31`)).status, 400);
    assert.equal((await get(`${base}/v1/instants?name=${"x".repeat(81)}`)).status, 400);
    assert.equal((await get(`${base}/v1/instants/..%2Fsecret`)).status, 400);
    assert.equal((await get(`${base}/api/v1/instants`)).status, 404);
    assert.equal((await fetch(`${base}/v1/instants`, { method: "POST" })).status, 405);
    assert.equal(state.calls, 0, "bad requests must never reach MyInstants");
  });

  await test("asks MyInstants with the token, and never shows the token", async () => {
    const r = await get(`${base}/v1/instants?name=vine%20boom`);
    assert.equal(r.status, 200);
    assert.equal(r.cache, "miss");
    assert.equal(state.lastAuth, "Token test-token");
    assert.ok(!r.text.includes("test-token"));
    assert.equal(JSON.parse(r.text).results.length, 3);
    assert.equal(state.calls, 1);
  });

  await test("the same search, spelled differently, is answered from the cache", async () => {
    for (const q of ["vine%20boom", "Vine%20%20Boom%20", "VINE+BOOM", "vine%20boom&page=1"]) {
      const r = await get(`${base}/v1/instants?name=${q}`);
      assert.equal(r.status, 200, q);
      assert.equal(r.cache, "hit", q);
    }
    assert.equal(state.calls, 1);
  });

  await test("many people asking at once cost one request", async () => {
    const before = state.calls;
    const rs = await Promise.all(Array.from({ length: 12 }, () => get(`${base}/v1/instants?name=airhorn`)));
    assert.ok(rs.every((r) => r.status === 200));
    assert.equal(state.calls - before, 1);
  });

  await test("one sound, by its slug", async () => {
    const r = await get(`${base}/v1/instants/Some-Sound-1`);
    assert.equal(r.status, 200);
    assert.equal(JSON.parse(r.text).slug, "some-sound-1");
    assert.equal((await get(`${base}/v1/instants/missing`)).status, 404);
  });

  await test("MyInstants answering with a web page is an error, and is not kept", async () => {
    await fetch(`http://127.0.0.1:${UP}/__mode?m=html`);
    const r = await get(`${base}/v1/instants?name=oops`);
    assert.equal(r.status, 502);
    await fetch(`http://127.0.0.1:${UP}/__mode?m=ok`);
    const again = await get(`${base}/v1/instants?name=oops`);
    assert.equal(again.status, 200);
    assert.equal(again.cache, "miss");
  });

  await test("the daily job keeps the first sounds of Browse ready", async () => {
    const before = state.calls;
    const r = await fetch(`${base}/cdn-cgi/handler/scheduled`);
    assert.equal(r.status, 200);
    await sleep(1500);
    assert.equal(state.calls - before, 4, "40 sounds = 4 pages of 10");
    const b = await get(`${base}/v1/instants?name=`);
    assert.equal(b.cache, "hit");
    assert.equal(JSON.parse(b.text).results.length, 10);
    assert.equal((await get(`${base}/v1/instants?name=&page=4`)).cache, "hit");
    assert.equal((await get(`${base}/v1/instants?name=&page=2`)).cache, "hit");
  });
});

await withWorker(8789, { BUDGET_PER_HOUR: "4", FRESH_LIST_SECONDS: "2", NO_RATE_LIMIT: "1" }, async (base) => {
  const before = state.calls;
  await test("the hourly budget is never exceeded; cached answers keep coming", async () => {
    for (const q of ["a1", "a2", "a3", "a4"]) assert.equal((await get(`${base}/v1/instants?name=${q}`)).status, 200, q);
    assert.equal(state.calls - before, 4);
    const busy = await get(`${base}/v1/instants?name=a5`);
    assert.equal(busy.status, 503);
    assert.ok(Number(busy.retry) > 0, "tells when to come back");
    assert.equal(JSON.parse(busy.text).error, "busy");
    assert.equal(state.calls - before, 4, "no fifth request to MyInstants");
    assert.equal((await get(`${base}/v1/instants?name=a1`)).cache, "hit");
  });
  await test("when the budget is used up an old answer stands in for a new one", async () => {
    await sleep(2500);        // a1 is no longer fresh, and nothing is left to ask with
    const r = await get(`${base}/v1/instants?name=a1`);
    assert.equal(r.status, 200);
    assert.equal(r.cache, "stale");
    assert.equal(state.calls - before, 4);
  });
});

await withWorker(8790, { BUDGET_PER_HOUR: "60", CLIENT_MISSES_PER_HOUR: "3", NO_RATE_LIMIT: "1" }, async (base) => {
  const before = state.calls;
  const as = (ip, url) => fetch(url, { headers: { "cf-connecting-ip": ip } }).then(async (r) => ({ status: r.status, cache: r.headers.get("x-eb-cache"), text: await r.text() }));
  await test("one person can only make the proxy ask MyInstants so often; the cache stays free", async () => {
    for (const q of ["b1", "b2", "b3"]) assert.equal((await as("9.9.9.9", `${base}/v1/instants?name=${q}`)).status, 200, q);
    const over = await as("9.9.9.9", `${base}/v1/instants?name=b4`);
    assert.equal(over.status, 429);
    assert.equal(JSON.parse(over.text).error, "too_many_searches");
    assert.equal(state.calls - before, 3, "the fourth never reached MyInstants");
    assert.equal((await as("9.9.9.9", `${base}/v1/instants?name=b1`)).cache, "hit", "what is cached is free");
  });
  await test("what one person asked for is free for the next", async () => {
    const r = await as("8.8.8.8", `${base}/v1/instants?name=b2`);
    assert.equal(r.status, 200);
    assert.equal(r.cache, "hit");
  });
});

await withWorker(8791, { BUDGET_PER_HOUR: "60" }, async (base) => {
  await test("a flood from one address is turned away before it costs anything", async () => {
    const rs = [];
    for (let i = 0; i < 20; i++) rs.push((await get(`${base}/v1/instants?name=flood`)).status);
    assert.ok(rs.includes(429), "some are refused: " + rs.join(","));
    assert.ok(rs.slice(0, 5).every((s) => s === 200), "the first ones go through");
  });
});

server.close();
console.log(failed ? `\n${failed} failed` : "\nall passed");
process.exit(failed ? 1 : 0);
