// EasyBoard's Sound Library proxy: the app asks this, this asks MyInstants (with the API token the app must not
// carry), and almost every answer comes from a cache that is shared by everybody.
//
//   GET /v1/instants?name=<search>&page=<n>   a search (empty name = the Browse list)
//   GET /v1/instants/<slug>                   one sound
//
// Nothing else is passed on. What people search for is never logged.

import { Gate } from "./gate.js";
export { Gate };

const NAME_MAX = 80;
const PAGE_MAX = 30;
const SLUG = /^[a-z0-9][a-z0-9_-]{0,120}$/i;

const JSON_HEADERS = { "content-type": "application/json; charset=utf-8" };
function reply(status, body, extra = {}) {
  return new Response(JSON.stringify(body), { status, headers: { ...JSON_HEADERS, ...extra } });
}

/** What was asked, cleaned up so that "Vine  Boom" and "vine boom" are the same cache entry; or {error}. */
export function parse(url) {
  const path = url.pathname.replace(/\/+$/, "");
  if (path === "/v1/instants") {
    let name = (url.searchParams.get("name") ?? "").normalize("NFKC").replace(/\s+/g, " ").trim().toLowerCase();
    if (name.length > NAME_MAX || /[\u0000-\u001f\u007f]/.test(name)) return { error: "bad_name" };
    const raw = url.searchParams.get("page");
    const page = raw === null || raw === "" ? 1 : Number(raw);
    if (!Number.isInteger(page) || page < 1 || page > PAGE_MAX) return { error: "bad_page" };
    return { kind: "list", name, page };
  }
  const m = path.match(/^\/v1\/instants\/([^/]+)$/);
  if (m) {
    let slug;
    try { slug = decodeURIComponent(m[1]); } catch { return { error: "bad_slug" }; }
    if (!SLUG.test(slug)) return { error: "bad_slug" };
    return { kind: "detail", slug: slug.toLowerCase() };
  }
  return { error: "not_found" };
}

async function who(request) {
  const ip = request.headers.get("cf-connecting-ip") || "unknown";
  const bytes = new TextEncoder().encode(`easyboard-library:${ip}`);
  const hash = await crypto.subtle.digest("SHA-256", bytes);
  return [...new Uint8Array(hash).slice(0, 8)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

export default {
  async fetch(request, env) {
    if (request.method !== "GET" && request.method !== "HEAD") return reply(405, { error: "method_not_allowed" });
    const url = new URL(request.url);
    const q = parse(url);
    if (q.error) return reply(q.error === "not_found" ? 404 : 400, { error: q.error });

    // one person can't use up everybody's share
    // (NO_RATE_LIMIT is only for the tests, which ask more often than a person would)
    if (env.RATE_LIMITER && !env.NO_RATE_LIMIT) {
      const who = request.headers.get("cf-connecting-ip") || "unknown";
      const { success } = await env.RATE_LIMITER.limit({ key: who });
      if (!success) return reply(429, { error: "rate_limited", message: "Too many requests. Wait a minute." }, { "retry-after": "60" });
    }

    // the one place that owns the cache and the budget (see gate.js). It is told who is asking only as a short hash
    // of the address, to count what one person costs; the address itself is never stored.
    const gate = env.GATE.get(env.GATE.idFromName("global"));
    const inner = new URL("https://gate/get");
    inner.searchParams.set("client", await who(request));
    inner.searchParams.set("kind", q.kind);
    if (q.kind === "list") {
      inner.searchParams.set("name", q.name);
      inner.searchParams.set("page", String(q.page));
    } else {
      inner.searchParams.set("slug", q.slug);
    }
    return gate.fetch(inner.toString());
  },

  // every third day: keep the Browse list fresh (see wrangler.toml)
  async scheduled(_event, env, ctx) {
    const gate = env.GATE.get(env.GATE.idFromName("global"));
    ctx.waitUntil(gate.fetch("https://gate/warm"));
  },
};
