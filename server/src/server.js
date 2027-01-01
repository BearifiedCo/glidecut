import { createServer } from "node:http";
import { createApp } from "./app.js";

const app = createApp({
  privateKeyPem: process.env.GLIDECUT_ED25519_PRIVATE_KEY,
  paddleSecret: process.env.PADDLE_WEBHOOK_SECRET,
  kid: process.env.GLIDECUT_TOKEN_KID,
  audience: process.env.GLIDECUT_AUDIENCE,
  productId: process.env.GLIDECUT_PRODUCT_ID,
  bundleId: process.env.GLIDECUT_BUNDLE_ID
});

const server = createServer((req, res) => {
  app.handle(req, res).catch(() => {
    res.writeHead(500, { "content-type": "application/json" });
    res.end(JSON.stringify({ error: "unavailable" }));
  });
});

const port = Number(process.env.PORT ?? 8787);
server.listen(port);
