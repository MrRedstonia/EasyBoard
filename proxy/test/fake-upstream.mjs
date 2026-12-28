// A stand-in for the MyInstants API, for the tests: checks the token, counts the requests, can misbehave.
import http from "node:http";

export function startFakeUpstream(port, token = "test-token") {
  const state = { calls: 0, mode: "ok", lastAuth: "", paths: [] };
  const server = http.createServer((req, res) => {
    const url = new URL(req.url, "http://x");
    if (url.pathname === "/__state") {
      res.setHeader("content-type", "application/json");
      return res.end(JSON.stringify(state));
    }
    if (url.pathname === "/__mode") {
      state.mode = url.searchParams.get("m") || "ok";
      return res.end("ok");
    }
    state.calls++;
    state.lastAuth = req.headers.authorization || "";
    state.paths.push(req.url);
    if (state.lastAuth !== `Token ${token}`) {
      res.statusCode = 401;
      return res.end(JSON.stringify({ detail: "Invalid token." }));
    }
    if (state.mode === "html") {
      res.setHeader("content-type", "text/html");
      return res.end("<html>browsable API</html>");
    }
    if (state.mode === "429") {
      res.statusCode = 429;
      return res.end("{}");
    }
    res.setHeader("content-type", "application/json");
    const detail = url.pathname.match(/^\/api\/v1\/instants\/([^/]+)\/$/);
    if (detail) {
      if (detail[1] === "missing") { res.statusCode = 404; return res.end("{}"); }
      return res.end(JSON.stringify({ slug: detail[1], title: detail[1], mp3: `/media/${detail[1]}.mp3` }));
    }
    const name = url.searchParams.get("name") || "";
    const page = Number(url.searchParams.get("page") || "1");
    const total = name === "" ? 60 : 3;
    const per = 10;           // (MyInstants gives 10 a page)
    const first = (page - 1) * per;
    const results = [];
    for (let i = first; i < Math.min(total, first + per); i++) {
      results.push({ slug: `${(name || "browse").replace(/\W+/g, "-")}-${i}`, title: `${name || "Browse"} ${i}`, mp3: `/media/${i}.mp3` });
    }
    res.end(JSON.stringify({ count: total, has_next: first + per < total, results }));
  });
  return new Promise((resolve) => server.listen(port, "127.0.0.1", () => resolve({ server, state })));
}
