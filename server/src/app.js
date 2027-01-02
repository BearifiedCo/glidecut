import { hashToken, randomToken, signEntitlement } from "./crypto.js";
import { safeLog } from "./log.js";
import { clientIP, createMemoryRateStore } from "./rateLimit.js";
import { createMemoryRepository } from "./memoryRepository.js";
import { safeEqual } from "./crypto.js";
import { decryptSecret, emailHmac, encryptSecret, loadSeparateKeys } from "./secrets.js";

const MAGIC_TTL_MS = 15 * 60 * 1000;
const MAX_BODY_BYTES = 64 * 1024;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const TEST_DATA_KEY = Buffer.alloc(32, 7).toString("base64");
const TEST_EMAIL_KEY = Buffer.alloc(32, 8).toString("base64");

export function createApp(options = {}) {
  if (!options.privateKeyPem) throw new Error("privateKeyPem is required");
  if (!options.paddleSecret) throw new Error("paddleSecret is required");

  const keys = options.dataKey && options.emailKey
    ? loadSeparateKeys(
      Buffer.isBuffer(options.dataKey) ? options.dataKey.toString("base64") : options.dataKey,
      Buffer.isBuffer(options.emailKey) ? options.emailKey.toString("base64") : options.emailKey
    )
    : loadSeparateKeys(TEST_DATA_KEY, TEST_EMAIL_KEY);
  const dataKey = keys.dataKey;
  const emailKey = keys.emailKey;
  const repo = options.repository ?? createMemoryRepository(dataKey, emailKey);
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
    siwaRevoker: options.siwaRevoker,
    cronSecret: options.cronSecret,
    dataKey,
    emailKey
  };

  async function entitlementFor(accountId) {
    const purchases = await repo.purchasesFor(accountId);
    const legacy = await repo.hasLegacy(accountId);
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

  async function sessionResponse(account) {
    const issued = await repo.issueSession(account.id);
    return {
      accountID: account.id,
      email: account.email,
      accessToken: issued.accessToken,
      refreshToken: issued.refreshToken,
      entitlement: await entitlementFor(account.id)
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

  async function accountFromAuth(req) {
    const header = req.headers.authorization ?? "";
    const token = header.startsWith("Bearer ") ? header.slice(7) : "";
    return repo.accountFromAccess(token);
  }

  async function limited(req, route, extra, limit) {
    const ip = clientIP(req);
    return rateStore.hit(`${route}:${ip}:${extra}`, limit, 15 * 60 * 1000);
  }

  async function revokeAppleToken(account) {
    if (!account?.appleRefreshToken || !config.siwaRevoker?.ready) return;
    try {
      await config.siwaRevoker.revoke(account.appleRefreshToken);
    } catch {
      safeLog("siwa_revoke_failed", {});
      await repo.enqueueRevokeRetry(encryptSecret(account.appleRefreshToken, dataKey));
    }
  }

  async function retryRevokes() {
    if (!config.siwaRevoker?.ready) return;
    const due = await repo.dueRevokeRetries();
    for (const row of due) {
      try {
        await config.siwaRevoker.revoke(decryptSecret(row.tokenCiphertext, dataKey));
        await repo.finishRevokeRetry(row.id, true);
      } catch {
        safeLog("siwa_revoke_retry_failed", {});
        await repo.finishRevokeRetry(row.id, false);
      }
    }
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
          await repo.putMagicLink(hashToken(token), {
            emailHmac: emailHmac(email, emailKey),
            emailCiphertext: encryptSecret(email, dataKey),
            claimGuest: false,
            expiresAt: Date.now() + MAGIC_TTL_MS
          });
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
        const record = await repo.takeMagicLink(hashToken(token));
        if (!record) return send(res, 400, { error: "invalid" });
        const email = decryptSecret(record.emailCiphertext, dataKey);
        let account = await repo.findAccountByEmail(email);
        if (!account) account = await repo.createAccount({ email });
        if (record.claimGuest) await repo.claimGuestPurchases(account.id, record.emailHmac);
        return send(res, 200, await sessionResponse(account));
      }

      if (req.method === "POST" && url.pathname === "/v1/auth/apple") {
        if (!(await limited(req, "apple", "signin", 10))) return send(res, 429, { error: "rate" });
        if (!config.verifyAppleIdentity) return send(res, 503, { error: "unconfigured" });
        const { json } = await readBody(req);
        const identity = await config.verifyAppleIdentity(json.identityToken);
        const authorizationCode = String(json.authorizationCode ?? "");
        if (!authorizationCode) return send(res, 400, { error: "invalid" });
        if (!config.siwaRevoker?.ready || !config.siwaRevoker.exchange) return send(res, 503, { error: "unconfigured" });
        const exchanged = await config.siwaRevoker.exchange(authorizationCode);
        const exchangedIdentity = await config.verifyAppleIdentity(exchanged.idToken);
        if (exchangedIdentity.sub !== identity.sub) return send(res, 401, { error: "unauthorized" });
        let account = await repo.findAccountByAppleSub(identity.sub);
        if (!account) account = await repo.createAccount({ appleSub: identity.sub, email: identity.email ?? null });
        await repo.setAppleRefreshToken(account.id, exchanged.refreshToken);
        return send(res, 200, await sessionResponse(await repo.findAccountById(account.id)));
      }

      if (req.method === "POST" && url.pathname === "/v1/auth/sign-out") {
        const { json } = await readBody(req);
        const refreshToken = String(json.refreshToken ?? "");
        if (!refreshToken) return send(res, 401, { error: "unauthorized" });
        await repo.revokeRefresh(refreshToken);
        return send(res, 200, { ok: true });
      }

      if (req.method === "POST" && url.pathname === "/v1/entitlements/refresh") {
        const { json } = await readBody(req);
        const accountHint = (await accountFromAuth(req))?.id ?? "anon";
        if (!(await limited(req, "refresh", accountHint, 30))) return send(res, 429, { error: "rate" });
        const rotated = await repo.rotateRefresh(String(json.refreshToken ?? ""));
        if (!rotated) return send(res, 401, { error: "unauthorized" });
        if (rotated.retry) return send(res, 409, { error: "retry" });
        if (rotated.reused) return send(res, 401, { error: "reuse" });
        return send(res, 200, {
          accessToken: rotated.accessToken,
          refreshToken: rotated.refreshToken,
          entitlement: await entitlementFor(rotated.session.accountId)
        });
      }

      if (req.method === "POST" && url.pathname === "/v1/purchases/apple") {
        const account = await accountFromAuth(req);
        if (!account) return send(res, 401, { error: "unauthorized" });
        const { json } = await readBody(req);
        if (!config.verifyAppleTransaction) return send(res, 503, { error: "unconfigured" });
        const decoded = await config.verifyAppleTransaction(json.signedTransaction);
        if (decoded.bundleId !== config.bundleId || decoded.productId !== config.productId) {
          return send(res, 400, { error: "invalid" });
        }
        if (decoded.revocationDate) return send(res, 403, { error: "revoked" });
        if (decoded.appAccountToken && decoded.appAccountToken !== account.id) {
          return send(res, 409, { error: "account" });
        }
        const attached = await repo.attachPurchase({
          accountId: account.id,
          source: "apple",
          originalTransactionId: decoded.originalTransactionId,
          productId: decoded.productId,
          environment: decoded.environment ?? "Sandbox"
        });
        if (attached.claimed) return send(res, 409, { error: "claimed" });
        safeLog("apple_purchase_attached", { source: "apple" });
        return send(res, 200, { entitlement: await entitlementFor(account.id) });
      }

      if (req.method === "POST" && url.pathname === "/v1/legacy/claim") {
        const account = await accountFromAuth(req);
        if (!account) return send(res, 401, { error: "unauthorized" });
        if (!config.verifyAppleAppTransaction) return send(res, 503, { error: "unconfigured" });
        const { json } = await readBody(req);
        const decoded = await config.verifyAppleAppTransaction(json.signedAppTransaction);
        const version = String(decoded.originalApplicationVersion ?? decoded.originalAppVersion ?? "");
        const transactionId = decoded.appTransactionId ?? decoded.originalTransactionId;
        if (decoded.bundleId !== config.bundleId || !(version === "0.2" || version.startsWith("0.2.")) || !transactionId) {
          return send(res, 403, { error: "legacy" });
        }
        const result = await repo.withTransaction((tx) => tx.claimLegacy(account.id, transactionId, "mas-app-transaction"));
        if (result.claimed) return send(res, 409, { error: "claimed" });
        return send(res, 200, { entitlement: await entitlementFor(account.id) });
      }

      if (req.method === "POST" && url.pathname === "/v1/account/delete") {
        const account = await accountFromAuth(req);
        if (!account) return send(res, 401, { error: "unauthorized" });
        await revokeAppleToken(account);
        await repo.deleteAccount(account.id);
        safeLog("account_deleted", {});
        return send(res, 200, { ok: true });
      }

      if (req.method === "POST" && url.pathname === "/v1/webhooks/paddle") {
        if (!config.paddleSecret) return send(res, 503, { error: "unconfigured" });
        const { raw, json } = await readBody(req);
        const { paddleEventId, verifyPaddleSignature } = await import("./paddle.js");
        if (!verifyPaddleSignature(raw, req.headers["paddle-signature"], config.paddleSecret)) {
          return send(res, 401, { error: "signature" });
        }
        const eventId = paddleEventId(json);
        if (!eventId) return send(res, 400, { error: "event" });
        const outcome = await repo.withTransaction(async (tx) => {
          if (!(await tx.claimEvent(`paddle:${eventId}`, "paddle"))) return { duplicate: true };
          const transactionId = json.data?.transaction_id ?? json.data?.id;
          const accountId = json.data?.custom_data?.account_id ?? null;
          if (accountId && (!UUID.test(accountId) || !(await tx.findAccountById(accountId)))) {
            const error = new Error("account");
            error.status = 400;
            throw error;
          }
          if (json.event_type === "transaction.completed" && transactionId) {
            const existing = await tx.getPurchase(transactionId);
            if (!existing) {
              const purchaserEmail = String(json.data?.customer?.email ?? json.data?.email ?? "").trim().toLowerCase();
              await tx.savePurchase({
                accountId,
                source: "paddle",
                originalTransactionId: transactionId,
                productId: config.productId,
                environment: "production",
                purchaserEmailHmac: purchaserEmail ? emailHmac(purchaserEmail, emailKey) : null,
                revoked: false
              });
            }
          }
          const action = json.data?.action;
          const status = json.data?.status;
          const approvedReversal = json.event_type === "adjustment.updated" || json.event_type === "adjustment.created";
          if (approvedReversal && ["refund", "chargeback"].includes(action) && status === "approved" && transactionId) {
            const purchase = await tx.getPurchase(transactionId);
            if (purchase) await tx.savePurchase({ ...purchase, revoked: true });
          }
          return { ok: true };
        });
        if (outcome.duplicate) return send(res, 200, { ok: true, duplicate: true });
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
        const signedTransaction = decoded.data?.signedTransactionInfo;
        if (typeof signedTransaction !== "string") return send(res, 400, { error: "transaction" });
        const transaction = await config.verifyAppleTransaction(signedTransaction);
        const outcome = await repo.withTransaction(async (tx) => {
          if (!(await tx.claimEvent(`apple:${eventId}`, "apple"))) return { duplicate: true };
          const original = transaction.originalTransactionId;
          if (["REFUND", "REVOKE"].includes(decoded.notificationType) && original) {
            const purchase = await tx.getPurchase(original);
            if (purchase) await tx.savePurchase({ ...purchase, revoked: true });
          }
          if (decoded.notificationType === "REFUND_REVERSED" && original) {
            await tx.clearPurchaseRevocation(original);
          }
          return { ok: true };
        });
        if (outcome.duplicate) return send(res, 200, { ok: true, duplicate: true });
        safeLog("apple_webhook", { type: decoded.notificationType });
        return send(res, 200, { ok: true });
      }

      if (req.method === "POST" && url.pathname === "/v1/webhooks/apple-signin") {
        if (!config.verifyAppleSignInNotification) return send(res, 503, { error: "unconfigured" });
        const { json } = await readBody(req);
        const signed = json.payload ?? json.signedPayload;
        const event = await config.verifyAppleSignInNotification(signed);
        safeLog("apple_signin_notification", { type: event.type });
        const eventId = `apple-signin:${event.sub}:${event.type}:${event.payload?.iat ?? ""}`;
        if (await repo.hasEvent(eventId)) return send(res, 200, { ok: true, duplicate: true });
        if ((event.type === "account-delete" || event.type === "consent-revoked") && event.sub) {
          const account = await repo.findAccountByAppleSub(event.sub);
          if (account) {
            await revokeAppleToken(account);
            await repo.deleteAccount(account.id);
          }
        }
        await repo.addEvent(eventId, "apple-signin");
        return send(res, 200, { ok: true });
      }

      if ((req.method === "GET" || req.method === "POST") && url.pathname === "/v1/cron/siwa-revoke-retry") {
        const header = String(req.headers.authorization ?? "");
        const presented = header.startsWith("Bearer ") ? header.slice(7) : "";
        if (!config.cronSecret || !presented || !safeEqual(hashToken(presented), hashToken(config.cronSecret))) {
          return send(res, 401, { error: "unauthorized" });
        }
        await retryRevokes();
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
          await repo.putMagicLink(hashToken(token), {
            emailHmac: emailHmac(email, emailKey),
            emailCiphertext: encryptSecret(email, dataKey),
            claimGuest: true,
            expiresAt: Date.now() + MAGIC_TTL_MS
          });
          await config.emailSender.sendMagicLink(email, token);
        }
        return send(res, 200, { ok: true });
      }

      return send(res, 404, { error: "not_found" });
    } catch (error) {
      if (error.status === 413) return send(res, 413, { error: "too_large" });
      if (error.status === 400) return send(res, 400, { error: error.message === "account" ? "account" : "invalid" });
      safeLog("request_failed", { path: url.pathname });
      return send(res, 400, { error: "invalid" });
    }
  }

  return { repository: repo, store: repo, config, handle, entitlementFor, retryRevokes };
}
