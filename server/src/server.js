import { createServer } from "node:http";
import { createApp } from "./app.js";
import { loadProductionConfig } from "./config.js";
import { createEmailSender } from "./email.js";
import { createPostgresStore } from "./persist.js";
import { createPostgresRateStore } from "./rateLimit.js";
import { createSiwaRevoker } from "./siwaRevoke.js";
import { createMemoryStore } from "./store.js";

const config = loadProductionConfig();
const store = await createPostgresStore(config.databaseUrl, createMemoryStore());
const rateStore = await createPostgresRateStore(config.databaseUrl);
const emailSender = createEmailSender({ apiKey: config.emailApiKey, from: process.env.EMAIL_FROM });
const siwaRevoker = createSiwaRevoker({
  teamId: process.env.APPLE_SIGNIN_TEAM_ID,
  clientId: process.env.APPLE_SIGNIN_CLIENT_ID,
  keyId: process.env.APPLE_SIGNIN_KEY_ID,
  privateKeyPem: process.env.APPLE_SIGNIN_PRIVATE_KEY
});

const app = createApp({ ...config, store, rateStore, emailSender, siwaRevoker });

const server = createServer((req, res) => {
  app.handle(req, res).catch(() => {
    res.writeHead(500, { "content-type": "application/json" });
    res.end(JSON.stringify({ error: "unavailable" }));
  });
});

const port = Number(process.env.PORT ?? 8787);
server.listen(port);
