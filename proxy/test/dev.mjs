// For trying the app against a local proxy: a fake MyInstants on :8799 and the Worker on :8788.
//   node test/dev.mjs      then      EASYBOARD_LIBRARY_URL=http://127.0.0.1:8788 easyboard
import { spawn } from "node:child_process";
import path from "node:path";
import { startFakeUpstream } from "./fake-upstream.mjs";

await startFakeUpstream(8799);
const child = spawn("npx", ["wrangler", "dev", "--port", "8788", "--var", "UPSTREAM:http://127.0.0.1:8799", "--var", "MYINSTANTS_TOKEN:test-token"],
  { stdio: "inherit", cwd: path.resolve(import.meta.dirname, "..") });
process.on("SIGINT", () => child.kill("SIGTERM"));
child.on("exit", () => process.exit(0));
