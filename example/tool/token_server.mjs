// Development token server: signs a Weloop widget JWT for a fixed test user.
//
// It stands in for your backend while you try the example. Do not deploy
// it: it signs a token for anyone who asks. Your real endpoint must sign
// for the user authenticated on the request.
//
//   WELOOP_IDENTIFY_SECRET=<secret> node tool/token_server.mjs
//
// Node 18+, no dependencies.

import { createHmac, randomUUID } from "node:crypto";
import { createServer } from "node:http";

const secret = process.env.WELOOP_IDENTIFY_SECRET;
if (!secret) {
  console.error("Set WELOOP_IDENTIFY_SECRET to the project's signing secret (Settings > Install in the dashboard).");
  process.exit(1);
}
const port = Number(process.env.PORT ?? 8787);

const base64url = (value) =>
  Buffer.from(JSON.stringify(value)).toString("base64url");

function signToken(user) {
  const now = Math.floor(Date.now() / 1000);
  const header = base64url({ alg: "HS256", typ: "JWT" });
  const payload = base64url({
    user_id: user.id,
    email: user.email,
    email_verified: true,
    name: user.name,
    iat: now,
    // Short-lived: Weloop refuses tokens that expire more than 1 hour out.
    exp: now + 10 * 60,
    // Single use: a new random ID for every token blocks replay.
    jti: randomUUID(),
  });
  const signature = createHmac("sha256", secret)
    .update(`${header}.${payload}`)
    .digest("base64url");
  return `${header}.${payload}.${signature}`;
}

const testUser = {
  id: process.env.TEST_USER_ID ?? "flutter-example-user",
  email: process.env.TEST_USER_EMAIL ?? "flutter.example@example.com",
  name: process.env.TEST_USER_NAME ?? "Flutter Example",
};

createServer((request, response) => {
  if (request.method !== "GET" || request.url !== "/weloop-token") {
    response.writeHead(404).end();
    return;
  }
  response
    .writeHead(200, {
      "Cache-Control": "no-store",
      "Content-Type": "application/json",
    })
    .end(JSON.stringify({ token: signToken(testUser) }));
}).listen(port, () => {
  console.log(`Token server on http://localhost:${port}/weloop-token`);
});
