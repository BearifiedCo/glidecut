import { createPrivateKey, generateKeyPairSync } from "node:crypto";
import { hashToken, randomToken, signEntitlement } from "./crypto.js";
import { safeLog } from "./log.js";
import {
  createAccount,
  createMemoryStore,
  deleteAccount,
  hitRateLimit,
  issueSession,
  rotateSession
} from "./store.js";
import { paddleEventId, verifyPaddleSignature } from "./paddle.js";

const MAGIC_TTL_MS = 15 * 60 * 1000;

export function createApp(options = {}) {
  const store = options.store ?? createMemoryStore();
  const config = {
    audience: options.audience ?? "studio.glidecut.entitlement",
    kid: options.kid ?? "gc-2027-a",
    productId: options.productId ?? "studio.glidecut.mac.pro",
    bundleId: options.bundleId ?? "studio.glidecut.mac",
    paddleSecret: options.paddleSecret ?? "test-paddle-secret",
    privateKeyPem: options.privateKeyPem ?? generateKeyPairSync("ed25519").privateKey.export({ type: "pkcs8", format: "pem" }),
    verifyAppleTransaction: options.verifyAppleTransaction,
    verifyAppleNotification: options.verifyAppleNotification,
    verifyAppleIdentity: options.verifyAppleIdentity ?? (async (token) => {
      throw new Error("apple identity verifier is not configured");
    })
  };

  function entitlementFor(accountId) {
    const purchases = [...store.purchases.values()].filter((item) => item.accountId === accountId && !item.revoked);
    const legacy = store.legacy.has(accountId);
    const now = Math.floor(Date.now() / 1000);
    return signEntitlement({
      privateKeyPem: config.privateKeyPem,
      kid: config.kid,
      claims: {
        sub: accountId,
        aud: config.audience,
        iat: now,
        exp: now + 60 * 60 * 24 * 30,
        pro: purchases.length > 0,
        legacy,
        revoked: false
      }
    });
  }

  function sessionResponse(account) {
    const issued = issueSession(store, account.id);
    return {
      accountID: account.id,
      email: account.email,
      refreshToken: issued.refreshToken,
      entitlement: entitlementFor(account.id)
    };
  }

  async function readJSON(req) {
    const chunks = [];
    for await (const chunk of req) chunks.push(chunk);
    const raw = Buffer.concat(chunks).toString("utf8");
    return { raw, json: raw ? JSON.parse(raw) : {} };
  }

  function send(res, status, body) {
    const payload = JSON.stringify(body);
    res.writeHead(status, {
      "content-type": "application/json",
      "cache-control": "no-store",
      "content-security-policy": "default-src 'none'; frame-ancestors 'none'",
      "referrer-policy": "no-referrer",
      "x-content-type-options": "nosniff"
    });
    res.end(payload);
  }

  function accountFromAuth(req) {
    const header = req.headers.authorization ?? "";
    const token = header.startsWith("Bearer ") ? header.slice(7) : "";
    const session = store.sessions.get(hashToken(token));
    if (!session || session.expiresAt < Date.now()) return null;
    return store.accounts.get(session.accountId) ?? null;
  }

  async function handle(req, res) {
    const url = new URL(req.url, "https://accounts.glidecut.app");
    const ip = req.socket?.remoteAddress ?? "local";

    if (req.method === "GET" && url.pathname === "/health") {
      return send(res, 200, { ok: true });
    }

    if (req.method === "POST" && url.pathname === "/v1/auth/magic/start") {
      if (!hitRateLimit(store, `magic:${ip}`, 5, 15 * 60 * 1000)) return send(res, 429, { error: "rate" });
      const { json } = await readJSON(req);
      const email = String(json.email ?? "").trim().toLowerCase();
      if (email.includes("@")) {
        const token = randomToken();
        store.magic.set(hashToken(token), { email, emailHash: hashToken(email), expiresAt: Date.now() + MAGIC_TTL_MS });
        safeLog("magic_link_issued", { emailHash: hashToken(email).slice(0, 12) });
      }
      return send(res, 200, { ok: true });
    }

    if (req.method === "POST" && url.pathname === "/v1/auth/magic/complete") {
      const { json } = await readJSON(req);
      const record = store.magic.get(hashToken(String(json.token ?? "")));
      if (!record || record.expiresAt < Date.now()) return send(res, 400, { error: "invalid" });
      store.magic.delete(hashToken(String(json.token)));
      let account = record.email && store.emailIndex.has(record.email)
        ? store.accounts.get(store.emailIndex.get(record.email))
        : null;
      if (!account) account = createAccount(store, { email: record.email ?? null });
      return send(res, 200, sessionResponse(account));
    }

    if (req.method === "POST" && url.pathname === "/v1/auth/apple") {
      if (!hitRateLimit(store, `apple:${ip}`, 10, 15 * 60 * 1000)) return send(res, 429, { error: "rate" });
      const { json } = await readJSON(req);
      const identity = await config.verifyAppleIdentity(json.identityToken);
      let account = store.appleIndex.has(identity.sub) ? store.accounts.get(store.appleIndex.get(identity.sub)) : null;
      if (!account) account = createAccount(store, { appleSub: identity.sub, email: identity.email ?? null });
      return send(res, 200, sessionResponse(account));
    }

    if (req.method === "POST" && url.pathname === "/v1/entitlements/refresh") {
      if (!hitRateLimit(store, `refresh:${ip}`, 30, 15 * 60 * 1000)) return send(res, 429, { error: "rate" });
      const { json } = await readJSON(req);
      const rotated = rotateSession(store, String(json.refreshToken ?? ""));
      if (!rotated) return send(res, 401, { error: "unauthorized" });
      return send(res, 200, {
        refreshToken: rotated.refreshToken,
        entitlement: entitlementFor(rotated.session.accountId)
      });
    }

    if (req.method === "POST" && url.pathname === "/v1/purchases/apple") {
      const account = accountFromAuth(req);
      if (!account) return send(res, 401, { error: "unauthorized" });
      const { json } = await readJSON(req);
      if (!config.verifyAppleTransaction) return send(res, 503, { error: "unconfigured" });
      const decoded = await config.verifyAppleTransaction(json.signedTransaction);
      if (decoded.bundleId !== config.bundleId || decoded.productId !== config.productId) {
        return send(res, 400, { error: "invalid" });
      }
      if (decoded.appAccountToken && decoded.appAccountToken !== account.id) {
        return send(res, 409, { error: "account" });
      }
      const existing = store.purchases.get(decoded.originalTransactionId);
      if (existing && existing.accountId && existing.accountId !== account.id) {
        return send(res, 409, { error: "claimed" });
      }
      store.purchases.set(decoded.originalTransactionId, {
        accountId: account.id,
        source: "apple",
        originalTransactionId: decoded.originalTransactionId,
        productId: decoded.productId,
        environment: decoded.environment ?? "Sandbox",
        revoked: Boolean(decoded.revocationDate)
      });
      safeLog("apple_purchase_attached", { source: "apple" });
      return send(res, 200, { entitlement: entitlementFor(account.id) });
    }

    if (req.method === "POST" && url.pathname === "/v1/legacy/claim") {
      const account = accountFromAuth(req);
      if (!account) return send(res, 401, { error: "unauthorized" });
      store.legacy.set(account.id, { source: "client", createdAt: Date.now() });
      return send(res, 200, { entitlement: entitlementFor(account.id) });
    }

    if (req.method === "POST" && url.pathname === "/v1/account/delete") {
      const account = accountFromAuth(req);
      if (!account) return send(res, 401, { error: "unauthorized" });
      deleteAccount(store, account.id);
      safeLog("account_deleted", {});
      return send(res, 200, { ok: true });
    }

    if (req.method === "POST" && url.pathname === "/v1/webhooks/paddle") {
      const { raw, json } = await readJSON(req);
      if (!verifyPaddleSignature(raw, req.headers["paddle-signature"], config.paddleSecret)) {
        return send(res, 401, { error: "signature" });
      }
      const eventId = paddleEventId(json);
      if (!eventId) return send(res, 400, { error: "event" });
      if (store.events.has(`paddle:${eventId}`)) return send(res, 200, { ok: true, duplicate: true });
      store.events.add(`paddle:${eventId}`);
      const transactionId = json.data?.id;
      const accountId = json.data?.custom_data?.account_id ?? null;
      if (json.event_type === "transaction.completed" && transactionId) {
        const existing = store.purchases.get(transactionId);
        if (!existing) {
          store.purchases.set(transactionId, {
            accountId,
            source: "paddle",
            originalTransactionId: transactionId,
            productId: config.productId,
            environment: "production",
            revoked: false
          });
        }
      }
      if ((json.event_type === "adjustment.created" || json.event_type === "transaction.canceled") && transactionId) {
        const purchase = store.purchases.get(transactionId);
        if (purchase) purchase.revoked = true;
      }
      safeLog("paddle_webhook", { type: json.event_type });
      return send(res, 200, { ok: true });
    }

    if (req.method === "POST" && url.pathname === "/v1/webhooks/apple") {
      const { json } = await readJSON(req);
      if (!config.verifyAppleNotification) return send(res, 503, { error: "unconfigured" });
      const decoded = await config.verifyAppleNotification(json.signedPayload);
      const eventId = decoded.notificationUUID;
      if (store.events.has(`apple:${eventId}`)) return send(res, 200, { ok: true, duplicate: true });
      store.events.add(`apple:${eventId}`);
      const original = decoded.data?.originalTransactionId ?? decoded.data?.signedTransactionInfo?.originalTransactionId;
      if (["REFUND", "REVOKE"].includes(decoded.notificationType) && original) {
        const purchase = store.purchases.get(original);
        if (purchase) purchase.revoked = true;
      }
      if (decoded.notificationType === "REFUND_REVERSED" && original) {
        const purchase = store.purchases.get(original);
        if (purchase) purchase.revoked = false;
      }
      safeLog("apple_webhook", { type: decoded.notificationType });
      return send(res, 200, { ok: true });
    }

    if (req.method === "POST" && url.pathname === "/v1/webhooks/apple-signin") {
      const { json } = await readJSON(req);
      safeLog("apple_signin_notification", { type: json.type ?? "unknown" });
      if (json.type === "account-delete" && json.sub) {
        const accountId = store.appleIndex.get(json.sub);
        if (accountId) deleteAccount(store, accountId);
      }
      return send(res, 200, { ok: true });
    }

    if (req.method === "POST" && url.pathname === "/v1/purchases/claim-guest") {
      if (!hitRateLimit(store, `claim:${ip}`, 5, 15 * 60 * 1000)) return send(res, 429, { error: "rate" });
      return send(res, 200, { ok: true });
    }

    return send(res, 404, { error: "not_found" });
  }

  return { store, config, handle, entitlementFor, createPrivateKey };
}
