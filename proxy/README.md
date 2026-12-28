# EasyBoard Library proxy

A small Cloudflare Worker between EasyBoard's **Sound Library** and the [MyInstants](https://www.myinstants.com) API.

- MyInstants' API needs a token. An app can't keep a token secret, so the token lives here and the app only talks to this.
- MyInstants allows 100 requests an hour for the token, shared by everybody. So nearly every answer comes from a cache
  that all users share (with MyInstants' permission), and the hourly budget is counted in one place.
- It does not log what people search for.

## What it does

| Route | |
|---|---|
| `GET /v1/instants?name=<search>&page=<n>` | A search. An empty `name` is the Browse list. |
| `GET /v1/instants/<slug>` | One sound. |

Nothing else is passed on. The answer is MyInstants' own JSON.

- **Cache.** Searches are kept for 24 hours, Browse for 4 days, single sounds for 7 days. "Vine  Boom" and "vine boom" are one
  entry. People asking for the same thing at once cost one request. One Durable Object keeps the cache for everybody
  (a cache per data center would multiply the requests by the number of data centers).
- **Budget.** At most `BUDGET_PER_HOUR` (90) requests an hour go to MyInstants. Past that, an old cached answer stands
  in (`x-eb-cache: stale`); a search nobody has made before gets `503 {"error":"busy","retry_after":<seconds>}`.
  If MyInstants itself answers 429, no more requests go out for the rest of the hour.
- **Browse job.** Every third day at 04:17 UTC the first `WARM_SOUNDS` (200, which is 20 pages of 10) sounds of Browse are
  fetched again, so opening the Library doesn't cost a request.
- **Per person.** Two limits, so one person can't use up everyone's share:
  15 requests a minute for each IP address (`RATE_LIMITER`, protects the Worker itself), and at most
  `CLIENT_MISSES_PER_HOUR` (20) times an hour that a person's request makes the proxy ask MyInstants (what is already in the
  cache is free). A person over that gets only cached answers, or "too many searches" for something new.
  The proxy only sees a short hash of the address, kept for an hour, never the address.
- **Checks.** The name is at most 80 characters, the page 1 to 30, and a slug is letters, digits, `-` and `_`.
  Anything else never reaches MyInstants.

## Deploy (once)

```
cd proxy
npm install
npx wrangler login
npx wrangler deploy
npx wrangler secret put MYINSTANTS_TOKEN     # paste the token from your MyInstants account settings
```

`wrangler deploy` prints the Worker's address (`https://easyboard-library.<your-account>.workers.dev`). Put it in
`PROXY` in `src/library.rs`. To raise the limits once MyInstants allows more, change `BUDGET_PER_HOUR` in
`wrangler.toml` and deploy again; the app needs no new version.

The token is never written in a file in this repository.

## Try it without a token

`npm test` starts the Worker locally against a fake MyInstants and checks the cache, the budget, the per-person limits, the stale
answers and the Browse job. `node test/dev.mjs` runs the same setup so you can point the app at it:

```
node test/dev.mjs
EASYBOARD_LIBRARY_URL=http://127.0.0.1:8788 easyboard
```

(`EASYBOARD_LIBRARY_URL` also lets the app use your own copy of this proxy.)
