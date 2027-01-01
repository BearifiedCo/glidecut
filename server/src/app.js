import { hashToken, randomToken, signEntitlement } from "./crypto.js";
import { safeLog } from "./log.js";
import { clientIP, createMemoryRateStore } from "./rateLimit.js";
import {
  accountFromAccess,
  createAccount,
  createMemoryStore,
  deleteAccount,
  issueSession,
  revokeAccess,
  rotateSession
} from "./store.js";
import { paddleEventId, verifyPaddleSignature } from "./paddle.js";
import { persistStore } from "./persist.js";

const MAGIC_TTL_MS = 15 * 60 * 1000;
const MAX_BODY_BYTES = 64 * 1024;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export function createApp(options = {}) {
  if (!options.privateKeyPem) throw new Error("privateKeyPem is required");
  if (!options.paddleSecret) throw new Error("paddleSecret is required");

  const store = options.store ?? createMemoryStore();
  const rateStore = options.rateStore ?? createMemoryRateStore();
  const config = {
    audience: options.audience ?? "studio.glidecut.mac",
    kid: options.kid ?? "gc-2027-a",
    productId: options.productId ?? "studio.glidecut.mac.pro",
    bundleId: options.bundleId ?? "studio.glidecut.mac",
    paddleSecret: options.paddleSecret,
    privateKeyPem: options.privateKeyPem,
    verifyAppleTransaction: options.verifyAppleTransaction,
    verifyAppleNotification: options.verifyAppleNotification,
    verifyAppleAppTransaction: options.verifyAppleAppTransaction,
    verifyAppleIdentity: options.verifyAppleIdentity,
    verifyAppleSignInNotification: options.verifyAppleSignInNotification,
    emailSender: options.emailSender,
    siwaRevoker: options.siwaRevoker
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
      accessToken: issued.accessToken,
      refreshToken: issued.refreshToken,
      entitlement: entitlementFor(account.id)
    };
  }

  async function readBody(req) {
    const chunks = [];
    let size = 0;
    for await (const chunk of req) {
      size += chunk.length;
      if (size > MAX_BODY_BYTES) {
        const error = new Error("too_large");
        error.status = 413;
        throw error;
      }
      chunks.push(chunk);
    }
    const raw = Buffer.concat(chunks).toString("utf8");
    return { raw, json: raw ? JSON.parse(raw) : {} };
  }

  function send(res, status, body) {
    res.writeHead(status, {
      "content-type": "application/json",
      "cache-control": "no-store",
      "content-security-policy": "default-src 'none'; frame-ancestors 'none'",
      "referrer-policy": "no-referrer",
      "x-content-type-options": "nosniff"
    });
    res.end(JSON.stringify(body));
  }

  function accountFromAuth(req) {
    const header = req.headers.authorization ?? "";
    const token = header.startsWith("Bearer ") ? header.slice(7) : "";
    return accountFromAccess(store, token);
  }

  async function limited(req, route, extra, limit) {
    const ip = clientIP(req);
    return rateStore.hit(`${route}:${ip}:${extra}`, limit, 15 * 60 * 1000);
  }

  async function handle(req, res) {
    const url = new URL(req.url, "https://accounts.glidecut.app");

    try {
      if (req.method === "GET" && url.pathname === "/health") {
        return send(res, 200, { ok: true });
      }

      if (req.method === "POST" && url.pathname === "/v1/auth/magic/start") {
        const { json } = await readBody(req);
        const email = String(json.email ?? "").trim().toLowerCase();
        if (!(await limited(req, "magic-start", hashToken(email || "none").slice(0, 16), 5))) {
          return send(res, 429, { error: "rate" });
        }
        if (email.includes("@")) {
          const token = randomToken();
          store.magic.set(hashToken(token), { email, expiresAt: Date.now() + MAGIC_TTL_MS });
          await persistStore(store);
          if (config.emailSender) await config.emailSender.sendMagicLink(email, token);
          safeLog("magic_link_issued", { emailHash: hashToken(email).slice(0, 12) });
        }
        return send(res, 200, { ok: true });
      }

      if (req.method === "POST" && url.pathname === "/v1/auth/magic/complete") {
        const { json } = await readBody(req);
        const token = String(json.token ?? "");
        if (!(await limited(req, "magic-complete", hashToken(token || "none").slice(0, 16), 8))) {
          return send(res, 429, { error: "rate" });
        }
        const record = store.magic.get(hashToken(token));
        if (!record || record.expiresAt < Date.now()) return send(res, 400, { error: "invalid" });
        store.magic.delete(hashToken(token));
        let account = store.emailIndex.has(record.email) ? store.accounts.get(store.emailIndex.get(record.email)) : null;
        if (!account) account = createAccount(store, { email: record.email });
        if (record.claimGuest || json.claimGuest) {
          const emailHash = hashToken(record.email);
          for (const purchase of store.purchases.values()) {
            if (!purchase.accountId && purchase.purchaserEmailHash === emailHash) purchase.accountId = account.id;
          }
        }
        await persistStore(store);
        return send(res, 200, sessionResponse(account));
      }

      if (req.method === "POST" && url.pathname === "/v1/auth/apple") {
        if (!(await limited(req, "apple", "signin", 10))) return send(res, 429, { error: "rate" });
        if (!config.verifyAppleIdentity) return send(res, 503, { error: "unconfigured" });
        const { json } = await readBody(req);
        const identity = await config.verifyAppleIdentity(json.identityToken);
        let account = store.appleIndex.has(identity.sub) ? store.accounts.get(store.appleIndex.get(identity.sub)) : null;
        if (!account) account = createAccount(store, { appleSub: identity.sub, email: identity.email ?? null });
        if (json.appleRefreshToken) account.appleRefreshToken = json.appleRefreshToken;
        await persistStore(store);
        return send(res, 200, sessionResponse(account));
      }

      if (req.method === "POST" && url.pathname === "/v1/auth/sign-out") {
        const header = req.headers.authorization ?? "";
        const token = header.startsWith("Bearer ") ? header.slice(7) : "";
        revokeAccess(store, token);
        await persistStore(store);
        return send(res, 200, { ok: true });
      }

      if (req.method === "POST" && url.pathname === "/v1/entitlements/refresh") {
        const { json } = await readBody(req);
        const accountHint = accountFromAuth(req)?.id ?? "anon";
        if (!(await limited(req, "refresh", accountHint, 30))) return send(res, 429, { error: "rate" });
        const rotated = rotateSession(store, String(json.refreshToken ?? ""));
        if (!rotated) return send(res, 401, { error: "unauthorized" });
        if (rotated.reused) {
          await persistStore(store);
          return send(res, 401, { error: "reuse" });
        }
        await persistStore(store);
        return send(res, 200, {
          accessToken: rotated.accessToken,
          refreshToken: rotated.refreshToken,
          entitlement: entitlementFor(rotated.session.accountId)
        });
      }

      if (req.method === "POST" && url.pathname === "/v1/purchases/apple") {
        const account = accountFromAuth(req);
        if (!account) return send(res, 401, { error: "unauthorized" });
        const { json } = await readBody(req);
        if (!config.verifyAppleTransaction) return send(res, 503, { error: "unconfigured" });
        const decoded = await config.verifyAppleTransaction(json.signedTransaction);
        if (decoded.bundleId !== config.bundleId || decoded.productId !== config.productId) {
          return send(res, 400, { error: "invalid" });
        }
        // Family Sharing can restore the IAP on-device, but a family member's
        // transaction carries the purchaser's appAccountToken. Cross-unlock
        // through another GlideCut account is rejected here.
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
        await persistStore(store);
        safeLog("apple_purchase_attached", { source: "apple" });
        return send(res, 200, { entitlement: entitlementFor(account.id) });
      }

      if (req.method === "POST" && url.pathname === "/v1/legacy/claim") {
        const account = accountFromAuth(req);
        if (!account) return send(res, 401, { error: "unauthorized" });
        if (!config.verifyAppleAppTransaction) return send(res, 503, { error: "unconfigured" });
        const { json } = await readBody(req);
        const decoded = await config.verifyAppleAppTransaction(json.signedAppTransaction);
        const version = String(decoded.originalApplicationVersion ?? decoded.originalAppVersion ?? "");
        const transactionId = decoded.appTransactionId ?? decoded.originalTransactionId;
        if (decoded.bundleId !== config.bundleId || !(version === "0.2" || version.startsWith("0.2.")) || !transactionId) {
          return send(res, 403, { error: "legacy" });
        }
        const claimedBy = store.legacyByTransaction.get(transactionId);
        if (claimedBy && claimedBy !== account.id) return send(res, 409, { error: "claimed" });
        store.legacy.set(account.id, { source: "mas-app-transaction", transactionId, createdAt: Date.now() });
        store.legacyByTransaction.set(transactionId, account.id);
        await persistStore(store);
        return send(res, 200, { entitlement: entitlementFor(account.id) });
      }

      if (req.method === "POST" && url.pathname === "/v1/account/delete") {
        const account = accountFromAuth(req);
        if (!account) return send(res, 401, { error: "unauthorized" });
        if (account.appleRefreshToken && config.siwaRevoker?.ready) {
          await config.siwaRevoker.revoke(account.appleRefreshToken);
        }
        deleteAccount(store, account.id);
        await persistStore(store);
        safeLog("account_deleted", {});
        return send(res, 200, { ok: true });
      }

      if (req.method === "POST" && url.pathname === "/v1/webhooks/paddle") {
        if (!config.paddleSecret) return send(res, 503, { error: "unconfigured" });
        const { raw, json } = await readBody(req);
        if (!verifyPaddleSignature(raw, req.headers["paddle-signature"], config.paddleSecret)) {
          return send(res, 401, { error: "signature" });
        }
        const eventId = paddleEventId(json);
        if (!eventId) return send(res, 400, { error: "event" });
        if (store.events.has(`paddle:${eventId}`)) return send(res, 200, { ok: true, duplicate: true });
        const transactionId = json.data?.transaction_id ?? json.data?.id;
        const accountId = json.data?.custom_data?.account_id ?? null;
        if (accountId && (!UUID.test(accountId) || !store.accounts.has(accountId))) {
          return send(res, 400, { error: "account" });
        }
        if (json.event_type === "transaction.completed" && transactionId) {
          const existing = store.purchases.get(transactionId);
          if (!existing) {
            const purchaserEmail = String(json.data?.customer?.email ?? json.data?.email ?? "").trim().toLowerCase();
            store.purchases.set(transactionId, {
              accountId,
              source: "paddle",
              originalTransactionId: transactionId,
              productId: config.productId,
              environment: "production",
              purchaserEmailHash: purchaserEmail ? hashToken(purchaserEmail) : null,
              revoked: false
            });
          }
        }
        const action = json.data?.action;
        const status = json.data?.status;
        const approvedReversal = json.event_type === "adjustment.updated" || json.event_type === "adjustment.created";
        if (approvedReversal && ["refund", "chargeback"].includes(action) && status === "approved" && transactionId) {
          const purchase = store.purchases.get(transactionId);
          if (purchase) purchase.revoked = true;
        }
        store.events.add(`paddle:${eventId}`);
        await persistStore(store);
        safeLog("paddle_webhook", { type: json.event_type });
        return send(res, 200, { ok: true });
      }

      if (req.method === "POST" && url.pathname === "/v1/webhooks/apple") {
        const { json } = await readBody(req);
        if (!config.verifyAppleNotification || !config.verifyAppleTransaction) {
          return send(res, 503, { error: "unconfigured" });
        }
        const decoded = await config.verifyAppleNotification(json.signedPayload);
        const eventId = decoded.notificationUUID;
        if (!eventId) return send(res, 400, { error: "event" });
        if (store.events.has(`apple:${eventId}`)) return send(res, 200, { ok: true, duplicate: true });
        const signedTransaction = decoded.data?.signedTransactionInfo;
        if (typeof signedTransaction !== "string") return send(res, 400, { error: "transaction" });
        const transaction = await config.verifyAppleTransaction(signedTransaction);
        const original = transaction.originalTransactionId;
        if (["REFUND", "REVOKE"].includes(decoded.notificationType) && original) {
          const purchase = store.purchases.get(original);
          if (purchase) purchase.revoked = true;
        }
        if (decoded.notificationType === "REFUND_REVERSED" && original) {
          const purchase = store.purchases.get(original);
          if (purchase) purchase.revoked = false;
        }
        store.events.add(`apple:${eventId}`);
        await persistStore(store);
        safeLog("apple_webhook", { type: decoded.notificationType });
        return send(res, 200, { ok: true });
      }

      if (req.method === "POST" && url.pathname === "/v1/webhooks/apple-signin") {
        if (!config.verifyAppleSignInNotification) return send(res, 503, { error: "unconfigured" });
        const { json } = await readBody(req);
        const signed = json.payload ?? json.signedPayload;
        const event = await config.verifyAppleSignInNotification(signed);
        safeLog("apple_signin_notification", { type: event.type });
        if ((event.type === "account-delete" || event.type === "consent-revoked") && event.sub) {
          const accountId = store.appleIndex.get(event.sub);
          if (accountId) deleteAccount(store, accountId);
        }
        return send(res, 200, { ok: true });
      }

      if (req.method === "POST" && url.pathname === "/v1/purchases/claim-guest") {
        if (!config.emailSender) return send(res, 501, { error: "not_implemented" });
        const { json } = await readBody(req);
        const email = String(json.email ?? "").trim().toLowerCase();
        if (!(await limited(req, "claim-guest", hashToken(email || "none").slice(0, 16), 5))) {
          return send(res, 429, { error: "rate" });
        }
        if (email.includes("@")) {
          const token = randomToken();
          store.magic.set(hashToken(token), { email, expiresAt: Date.now() + MAGIC_TTL_MS, claimGuest: true });
          await persistStore(store);
          await config.emailSender.sendMagicLink(email, token);
        }
        return send(res, 200, { ok: true });
      }

      if (req.method === "POST" && url.pathname === "/v1/auth/apple/revoke") {
        if (!config.siwaRevoker?.ready) return send(res, 501, { error: "not_implemented" });
        const { json } = await readBody(req);
        await config.siwaRevoker.revoke(String(json.token ?? ""));
        return send(res, 200, { ok: true });
      }

      return send(res, 404, { error: "not_found" });
    } catch (error) {
      if (error.status === 413) return send(res, 413, { error: "too_large" });
      safeLog("request_failed", { path: url.pathname });
      return send(res, 400, { error: "invalid" });
    }
  }

  return { store, config, handle, entitlementFor };
}
