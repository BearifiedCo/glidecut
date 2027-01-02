import { createServer } from "node:http";
import { createApp } from "./app.js";
import { loadProductionConfig } from "./config.js";

const config = loadProductionConfig();
const app = createApp(config);

const server = createServer((req, res) => {
  app.handle(req, res).catch(() => {
    res.writeHead(500, { "content-type": "application/json" });
    res.end(JSON.stringify({ error: "unavailable" }));
  });
});

const port = Number(process.env.PORT ?? 8787);
server.listen(port);
