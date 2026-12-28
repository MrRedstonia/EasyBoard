// The Durable Object behind the proxy: ONE instance for everybody. It keeps
//   - the cache (SQLite): an answer that anyone asked for is kept and handed to everyone else, for a long time
//     (sounds on MyInstants hardly ever change), and kept even longer as a stand-in when MyInstants can't be asked;
//   - the budget: how many times MyInstants was asked in the last hour (it allows 100), so the limit is never hit.
// A cache per data center (the Workers Cache API) would multiply the requests by the number of data centers; this doesn't.

const HOUR = 3600_000;
const FRESH_LIST_MS = 24 * HOUR;       // a search or the Browse list
const FRESH_DETAIL_MS = 7 * 24 * HOUR; // one sound
const FRESH_BROWSE_MS = 4 * 24 * HOUR; // the Browse list (kept ready by the job that runs every third day)
const KEEP_MS = 30 * 24 * HOUR;        // kept as a stand-in this long
const MAX_ROWS = 4000;
const WARM_PAGES_MAX = 30;
const WARM_RESERVE = 15;               // the daily job never spends the last requests of the hour

const JSON_HEADERS = { "content-type": "application/json; charset=utf-8" };

function reply(status, body, extra = {}) {
  return new Response(typeof body === "string" ? body : JSON.stringify(body), { status, headers: { ...JSON_HEADERS, ...extra } });
}

export class Gate {
  constructor(ctx, env) {
    this.ctx = ctx;
    this.env = env;
    this.sql = ctx.storage.sql;
    this.inflight = new Map();
    this.sql.exec("CREATE TABLE IF NOT EXISTS cache (key TEXT PRIMARY KEY, body TEXT NOT NULL, fetched INTEGER NOT NULL)");
    this.sql.exec("CREATE TABLE IF NOT EXISTS calls (ts INTEGER NOT NULL)");
    // who made the proxy ask MyInstants in the last hour (a short hash, nothing that says who)
    this.sql.exec("CREATE TABLE IF NOT EXISTS clients (client TEXT NOT NULL, ts INTEGER NOT NULL)");
  }

  // (FRESH_LIST_SECONDS is only for the tests, to not wait a day)
  get freshList() { return Number(this.env.FRESH_LIST_SECONDS) > 0 ? Number(this.env.FRESH_LIST_SECONDS) * 1000 : FRESH_LIST_MS; }
  get budget() { return Math.max(1, Number(this.env.BUDGET_PER_HOUR) || 90); }
  get clientMisses() { return Math.max(1, Number(this.env.CLIENT_MISSES_PER_HOUR) || 20); }
  get upstream() { return (this.env.UPSTREAM || "https://www.myinstants.com").replace(/\/+$/, ""); }

  /** (requests left this hour, seconds until one frees up) */
  budgetLeft(now = Date.now()) {
    this.sql.exec("DELETE FROM calls WHERE ts < ?", now - HOUR);
    const rows = this.sql.exec("SELECT ts FROM calls ORDER BY ts ASC").toArray();
    const left = this.budget - rows.length;
    const wait = rows.length ? Math.max(1, Math.ceil((rows[0].ts + HOUR - now) / 1000)) : 0;
    return { left, wait };
  }

  /** (how many more times this person may make the proxy ask MyInstants this hour, seconds until one frees up) */
  clientLeft(client, now = Date.now()) {
    this.sql.exec("DELETE FROM clients WHERE ts < ?", now - HOUR);
    const rows = this.sql.exec("SELECT ts FROM clients WHERE client = ? ORDER BY ts ASC", client).toArray();
    return { left: this.clientMisses - rows.length, wait: rows.length ? Math.max(1, Math.ceil((rows[0].ts + HOUR - now) / 1000)) : 0 };
  }

  async fetch(request) {
    const u = new URL(request.url);
    if (u.pathname === "/warm") return this.warm();
    const kind = u.searchParams.get("kind");
    const client = (u.searchParams.get("client") || "").slice(0, 32);
    if (kind === "list") {
      const name = u.searchParams.get("name") ?? "";
      const page = Number(u.searchParams.get("page") || "1");
      return this.answer(this.listTarget(name, page), { client });
    }
    if (kind === "detail") return this.answer(this.detailTarget(u.searchParams.get("slug") ?? ""), { client });
    return reply(400, { error: "bad_request" });
  }

  listTarget(name, page) {
    let path = `/api/v1/instants/?name=${encodeURIComponent(name)}`;
    if (page > 1) path += `&page=${page}`;
    return { key: `list:${name}:${page}`, path, fresh: name === "" ? FRESH_BROWSE_MS : this.freshList };
  }
  detailTarget(slug) {
    return { key: `detail:${slug}`, path: `/api/v1/instants/${encodeURIComponent(slug)}/`, fresh: FRESH_DETAIL_MS };
  }

  row(key) {
    return this.sql.exec("SELECT body, fetched FROM cache WHERE key = ?", key).toArray()[0] || null;
  }

  /** The answer for a target: from the cache when it is fresh, else from MyInstants (if the budget allows), else a stale one. */
  async answer(t, { force = false, spare = 0, client = "" } = {}) {
    const now = Date.now();
    const row = this.row(t.key);
    if (row && !force && now - row.fetched < t.fresh) return this.fromRow(row, "hit");

    // the same thing asked by several people at once costs one request
    if (this.inflight.has(t.key)) return (await this.inflight.get(t.key)).clone();
    const p = this.refresh(t, row, spare, client);
    this.inflight.set(t.key, p);
    try {
      return (await p).clone();
    } finally {
      this.inflight.delete(t.key);
    }
  }

  fromRow(row, how) {
    return reply(200, row.body, { "x-eb-cache": how, "cache-control": "public, max-age=300" });
  }

  async refresh(t, row, spare, client) {
    // one person can't make the proxy spend everybody's share (the daily job has no client)
    if (client) {
      const c = this.clientLeft(client);
      if (c.left <= 0) {
        if (row) return this.fromRow(row, "stale");
        return reply(429, { error: "too_many_searches", message: "You are searching too fast. Wait a while and try again.", retry_after: c.wait }, { "retry-after": String(c.wait) });
      }
    }
    const { left, wait } = this.budgetLeft();
    if (left - spare <= 0) {
      if (row) return this.fromRow(row, "stale");
      return reply(503, { error: "busy", message: "The sound service is busy right now. Try again in a little while.", retry_after: wait }, { "retry-after": String(wait) });
    }
    // counted before asking: a request that fails still counted against the limit
    this.sql.exec("INSERT INTO calls (ts) VALUES (?)", Date.now());
    if (client) this.sql.exec("INSERT INTO clients (client, ts) VALUES (?, ?)", client, Date.now());
    let resp;
    try {
      resp = await fetch(this.upstream + t.path, {
        headers: {
          authorization: `Token ${this.env.MYINSTANTS_TOKEN}`,
          accept: "application/json",
          "user-agent": "EasyBoard-LibraryProxy/1",
        },
        signal: AbortSignal.timeout(15000),
      });
    } catch {
      return row ? this.fromRow(row, "stale") : reply(502, { error: "upstream_unreachable", message: "The sound service could not be reached." });
    }
    if (resp.status === 404) return reply(404, { error: "not_found" });
    if (resp.status === 429) {
      // MyInstants says we are over: stop asking for the rest of the hour (counts as a full budget)
      const now = Date.now();
      for (let i = 0; i < this.budget; i++) this.sql.exec("INSERT INTO calls (ts) VALUES (?)", now);
    }
    let text = "";
    let ok = resp.ok;
    if (ok) {
      text = await resp.text();
      try {
        const v = JSON.parse(text);
        if (typeof v !== "object" || v === null) ok = false;
      } catch {
        ok = false;      // e.g. an HTML page instead of data
      }
    }
    if (!ok) {
      if (row) return this.fromRow(row, "stale");
      const s = resp.status === 429 ? 503 : 502;
      return reply(s, { error: s === 503 ? "busy" : "upstream_error", message: "The sound service is not answering properly right now." }, s === 503 ? { "retry-after": "300" } : {});
    }
    this.sql.exec("INSERT OR REPLACE INTO cache (key, body, fetched) VALUES (?, ?, ?)", t.key, text, Date.now());
    this.prune();
    return reply(200, text, { "x-eb-cache": "miss", "cache-control": "public, max-age=300" });
  }

  prune() {
    const now = Date.now();
    this.sql.exec("DELETE FROM cache WHERE fetched < ?", now - KEEP_MS);
    const n = this.sql.exec("SELECT COUNT(*) AS n FROM cache").one().n;
    if (n > MAX_ROWS) {
      this.sql.exec("DELETE FROM cache WHERE key IN (SELECT key FROM cache ORDER BY fetched ASC LIMIT ?)", n - MAX_ROWS);
    }
  }

  /** The job that runs every third day: the first WARM_SOUNDS sounds of the Browse list, fetched again whatever their age. */
  async warm() {
    const want = Math.max(1, Number(this.env.WARM_SOUNDS) || 100);
    let have = 0;
    let pages = 0;
    for (let page = 1; page <= WARM_PAGES_MAX && have < want; page++) {
      const r = await this.answer(this.listTarget("", page), { force: true, spare: WARM_RESERVE });
      pages++;
      if (!r.ok) break;
      let v;
      try { v = await r.json(); } catch { break; }
      have += Array.isArray(v.results) ? v.results.length : 0;
      if (!(v.has_next ?? v.next)) break;
    }
    return reply(200, { warmed_pages: pages, sounds: have });
  }
}
