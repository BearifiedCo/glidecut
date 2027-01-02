import assert from "node:assert/strict";
import { generateKeyPairSync, createHmac, createSign } from "node:crypto";
import { createServer } from "node:http";
import test from "node:test";
import { createApp } from "../src/app.js";
import { loadProductionConfig } from "../src/config.js";
import { signEntitlement, verifyEntitlement } from "../src/crypto.js";
import { createAppleSignInVerifier } from "../src/appleSignIn.js";
import { clientIP } from "../src/rateLimit.js";

function keys() {
  const pair = generateKeyPairSync("ed25519");
  return {
    privateKeyPem: pair.privateKey.export({ type: "pkcs8", format: "pem" }),
    publicKeyPem: pair.publicKey.export({ type: "spki", format: "pem" })
  };
}

function testApp(extra = {}) {
  const { privateKeyPem } = keys();
  const siwaRevoker = extra.siwaRevoker ?? {
    ready: true,
    exchange: async () => ({ refreshToken: "apple-refresh", idToken: "exchanged" }),
    revoke: async () => {}
  };
  return createApp({
    privateKeyPem,
    paddleSecret: "secret",
    verifyAppleIdentity: async () => ({ sub: "apple-sub" }),
    ...extra,
    siwaRevoker,
    privateKeyPem: extra.privateKeyPem ?? privateKeyPem
  });
}

async function listen(app) {
  const server = createServer((req, res) => app.handle(req, res));
  await new Promise((resolve) => server.listen(0, resolve));
  const { port } = server.address();
  return { server, url: `http://127.0.0.1:${port}` };
}

async function signIn(url, app) {
  app.config.verifyAppleIdentity = async () => ({ sub: "apple-sub", email: "relay@privaterelay.appleid.com" });
  const signedIn = await fetch(`${url}/v1/auth/apple`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ identityToken: "fake", authorizationCode: "auth-code" }) });
  return signedIn.json();
}

test("H3/H5 createApp and production startup fail closed without secrets", () => {
  assert.throws(() => createApp({ paddleSecret: "secret" }), /privateKeyPem/);
  assert.throws(() => createApp({ privateKeyPem: keys().privateKeyPem }), /paddleSecret/);
  assert.throws(() => loadProductionConfig({}), /Missing required production config/);
});

test("signed entitlement verifies and rejects tampering, expiry and revocation", () => {
  const { privateKeyPem, publicKeyPem } = keys();
  const now = Math.floor(Date.now() / 1000);
  const token = signEntitlement({
    privateKeyPem,
    kid: "gc-2027-a",
    claims: { sub: "11111111-1111-1111-1111-111111111111", aud: "studio.glidecut.mac", iat: now, exp: now + 60, pro: true, legacy: false, revoked: false }
  });
  assert.equal(verifyEntitlement(token, publicKeyPem, { audience: "studio.glidecut.mac", now }).payload.pro, true);
  const expired = signEntitlement({
    privateKeyPem,
    kid: "gc-2027-a",
    claims: { sub: "11111111-1111-1111-1111-111111111111", aud: "studio.glidecut.mac", iat: now - 120, exp: now - 10, pro: true, legacy: false, revoked: false }
  });
  assert.throws(() => verifyEntitlement(expired, publicKeyPem, { audience: "studio.glidecut.mac", now }), /expired/);
});

test("M3 access tokens authorize requests and refresh reuse revokes the family", async () => {
  const app = testApp({ verifyAppleIdentity: async () => ({ sub: "apple-sub" }) });
  const { server, url } = await listen(app);
  try {
    const session = await signIn(url, app);
    assert.ok(session.accessToken);
    const refresh = await fetch(`${url}/v1/entitlements/refresh`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ refreshToken: session.refreshToken }) });
    const rotated = await refresh.json();
    assert.equal(refresh.status, 200);
    assert.notEqual(rotated.refreshToken, session.refreshToken);
    const reuse = await fetch(`${url}/v1/entitlements/refresh`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ refreshToken: session.refreshToken }) });
    assert.equal(reuse.status, 401);
    const afterReuse = await fetch(`${url}/v1/entitlements/refresh`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ refreshToken: rotated.refreshToken }) });
    assert.equal(afterReuse.status, 401);
    const missingRefresh = await fetch(`${url}/v1/auth/sign-out`, { method: "POST", headers: { authorization: `Bearer ${session.accessToken}`, "content-type": "application/json" }, body: "{}" });
    assert.equal(missingRefresh.status, 401);
    const signedOut = await fetch(`${url}/v1/auth/sign-out`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ refreshToken: rotated.refreshToken }) });
    assert.equal(signedOut.status, 200);
    const afterSignOut = await fetch(`${url}/v1/entitlements/refresh`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ refreshToken: rotated.refreshToken }) });
    assert.equal(afterSignOut.status, 401);
  } finally {
    server.close();
  }
});

test("H1 legacy claim requires a verified 0.2 AppTransaction", async () => {
  const app = testApp({
    verifyAppleIdentity: async () => ({ sub: "apple-sub" }),
    verifyAppleAppTransaction: async (jws) => {
      if (jws !== "good-jws") throw new Error("bad");
      return { bundleId: "studio.glidecut.mac", originalApplicationVersion: "0.2.0", appTransactionId: "app-tx-1" };
    }
  });
  const { server, url } = await listen(app);
  try {
    const session = await signIn(url, app);
    const denied = await fetch(`${url}/v1/legacy/claim`, { method: "POST", headers: { authorization: `Bearer ${session.accessToken}`, "content-type": "application/json" }, body: JSON.stringify({}) });
    assert.equal(denied.status, 400);
    const granted = await fetch(`${url}/v1/legacy/claim`, { method: "POST", headers: { authorization: `Bearer ${session.accessToken}`, "content-type": "application/json" }, body: JSON.stringify({ signedAppTransaction: "good-jws" }) });
    assert.equal(granted.status, 200);
    assert.equal((await app.repository.inspect()).legacy.size, 1);
  } finally {
    server.close();
  }
});

test("H2 SIWA notifications are rejected unless the signed payload verifies", async () => {
  const unconfigured = testApp();
  const first = await listen(unconfigured);
  const missing = await fetch(`${first.url}/v1/webhooks/apple-signin`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ type: "account-delete", sub: "apple-sub" }) });
  assert.equal(missing.status, 503);
  first.server.close();

  const { publicKey, privateKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });
  const jwk = publicKey.export({ format: "jwk" });
  jwk.kid = "apple-test";
  jwk.alg = "RS256";
  const verifier = createAppleSignInVerifier({ audience: "studio.glidecut.mac", getJwks: async () => ({ keys: [jwk] }) });
  const now = Math.floor(Date.now() / 1000);
  const header = Buffer.from(JSON.stringify({ alg: "RS256", kid: "apple-test" })).toString("base64url");
  const payload = Buffer.from(JSON.stringify({
    iss: "https://appleid.apple.com",
    aud: "studio.glidecut.mac",
    exp: now + 60,
    events: JSON.stringify({ type: "account-delete", sub: "apple-sub" })
  })).toString("base64url");
  const signer = createSign("RSA-SHA256");
  signer.update(`${header}.${payload}`);
  const jwt = `${header}.${payload}.${signer.sign(privateKey).toString("base64url")}`;

  const app = testApp({
    verifyAppleIdentity: async () => ({ sub: "apple-sub" }),
    verifyAppleSignInNotification: (token) => verifier.verifyNotification(token)
  });
  const { server, url } = await listen(app);
  try {
    await signIn(url, app);
    const unsigned = await fetch(`${url}/v1/webhooks/apple-signin`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ type: "account-delete", sub: "apple-sub" }) });
    assert.equal(unsigned.status, 400);
    assert.equal((await app.repository.inspect()).accounts.size, 1);
    const verified = await fetch(`${url}/v1/webhooks/apple-signin`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ payload: jwt }) });
    assert.equal(verified.status, 200);
    assert.equal((await app.repository.inspect()).accounts.size, 0);
  } finally {
    server.close();
  }
});

test("H3 paddle revokes only approved refunds or chargebacks and validates account IDs", async () => {
  const app = testApp({ verifyAppleIdentity: async () => ({ sub: "apple-sub" }) });
  const { server, url } = await listen(app);
  try {
    const session = await signIn(url, app);
    const complete = JSON.stringify({ event_id: "evt_1", event_type: "transaction.completed", data: { id: "txn_1", custom_data: { account_id: session.accountID } } });
    const ts = Math.floor(Date.now() / 1000);
    const sign = (body) => createHmac("sha256", "secret").update(`${ts}:${body}`).digest("hex");
    const headers = (body) => ({ "content-type": "application/json", "paddle-signature": `ts=${ts};h1=${sign(body)}` });
    assert.equal((await fetch(`${url}/v1/webhooks/paddle`, { method: "POST", headers: headers(complete), body: complete })).status, 200);

    const pending = JSON.stringify({ event_id: "evt_2", event_type: "adjustment.created", data: { id: "txn_1", action: "refund", status: "pending_approval" } });
    await fetch(`${url}/v1/webhooks/paddle`, { method: "POST", headers: headers(pending), body: pending });
    assert.equal((await app.repository.getPurchase("txn_1")).revoked, false);

    const approved = JSON.stringify({ event_id: "evt_3", event_type: "adjustment.updated", data: { id: "txn_1", action: "refund", status: "approved" } });
    await fetch(`${url}/v1/webhooks/paddle`, { method: "POST", headers: headers(approved), body: approved });
    assert.equal((await app.repository.getPurchase("txn_1")).revoked, true);

    const badAccount = JSON.stringify({ event_id: "evt_4", event_type: "transaction.completed", data: { id: "txn_2", custom_data: { account_id: "not-a-uuid" } } });
    assert.equal((await fetch(`${url}/v1/webhooks/paddle`, { method: "POST", headers: headers(badAccount), body: badAccount })).status, 400);
  } finally {
    server.close();
  }
});

test("H4 apple refund notifications decode signedTransactionInfo", async () => {
  const app = testApp({
    verifyAppleNotification: async (payload) => payload,
    verifyAppleTransaction: async (jws) => {
      assert.equal(jws, "signed-transaction-jws");
      return { originalTransactionId: "1001", bundleId: "studio.glidecut.mac", productId: "studio.glidecut.mac.pro" };
    }
  });
  const { server, url } = await listen(app);
  try {
    await app.repository.savePurchase({ accountId: null, source: "apple", originalTransactionId: "1001", productId: "studio.glidecut.mac.pro", environment: "Sandbox", revoked: false });
    const realistic = {
      signedPayload: {
        notificationUUID: "n1",
        notificationType: "REFUND",
        data: { bundleId: "studio.glidecut.mac", signedTransactionInfo: "signed-transaction-jws" }
      }
    };
    const first = await fetch(`${url}/v1/webhooks/apple`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(realistic) });
    assert.equal(first.status, 200);
    assert.equal((await app.repository.getPurchase("1001")).revoked, true);
    const replay = await fetch(`${url}/v1/webhooks/apple`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(realistic) });
    assert.equal((await replay.json()).duplicate, true);
  } finally {
    server.close();
  }
});

test("M4 rate limits use forwarded client IP and magic complete is limited", async () => {
  assert.equal(clientIP({ headers: { "x-forwarded-for": "203.0.113.9, 10.0.0.1" }, socket: { remoteAddress: "127.0.0.1" } }), "203.0.113.9");
  const app = testApp();
  const { server, url } = await listen(app);
  try {
    let last = 200;
    for (let i = 0; i < 9; i += 1) {
      const response = await fetch(`${url}/v1/auth/magic/complete`, {
        method: "POST",
        headers: { "content-type": "application/json", "x-forwarded-for": "203.0.113.9" },
        body: JSON.stringify({ token: "same-token" })
      });
      last = response.status;
    }
    assert.equal(last, 429);
  } finally {
    server.close();
  }
});

test("N1 one AppTransaction cannot grant legacy to two accounts", async () => {
  const app = testApp({
    verifyAppleAppTransaction: async () => ({ bundleId: "studio.glidecut.mac", originalApplicationVersion: "0.2", appTransactionId: "shared-tx" })
  });
  const { server, url } = await listen(app);
  try {
    app.config.verifyAppleIdentity = async () => ({ sub: "one" });
    const first = await (await fetch(`${url}/v1/auth/apple`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ identityToken: "a", authorizationCode: "code-a" }) })).json();
    app.config.verifyAppleIdentity = async () => ({ sub: "two" });
    const second = await (await fetch(`${url}/v1/auth/apple`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ identityToken: "b", authorizationCode: "code-b" }) })).json();
    const claim = (token) => fetch(`${url}/v1/legacy/claim`, { method: "POST", headers: { authorization: `Bearer ${token}`, "content-type": "application/json" }, body: JSON.stringify({ signedAppTransaction: "jws" }) });
    assert.equal((await claim(first.accessToken)).status, 200);
    assert.equal((await claim(second.accessToken)).status, 409);
  } finally {
    server.close();
  }
});

test("N3 magic links are emailed and stored without the raw token", async () => {
  const { createMemoryEmailSender } = await import("../src/email.js");
  const emailSender = createMemoryEmailSender();
  const app = testApp({ emailSender });
  const { server, url } = await listen(app);
  try {
    await fetch(`${url}/v1/auth/magic/start`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ email: "buyer@example.com" }) });
    assert.equal(emailSender.sent.length, 1);
    const stored = [...(await app.repository.inspect()).magic.values()][0];
    assert.equal(stored.emailCiphertext.includes("buyer@example.com"), false);
    assert.equal(JSON.stringify(stored).includes(emailSender.sent[0].token), false);
  } finally {
    server.close();
  }
});

test("N5 webhook events are recorded only after fulfillment", async () => {
  const app = testApp({
    verifyAppleNotification: async (payload) => payload,
    verifyAppleTransaction: async () => { throw new Error("decode failed"); }
  });
  const { server, url } = await listen(app);
  try {
    const response = await fetch(`${url}/v1/webhooks/apple`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ signedPayload: { notificationUUID: "n-fail", notificationType: "REFUND", data: { signedTransactionInfo: "bad" } } })
    });
    assert.equal(response.status, 400);
    assert.equal(await app.repository.hasEvent("apple:n-fail"), false);
  } finally {
    server.close();
  }
});

test("guest claim attaches an unowned Paddle purchase after email proof", async () => {
  const { createMemoryEmailSender } = await import("../src/email.js");
  const emailSender = createMemoryEmailSender();
  const app = testApp({ emailSender });
  const { server, url } = await listen(app);
  try {
    const { emailHmac, loadDataKey } = await import("../src/secrets.js");
    await app.repository.savePurchase({ accountId: null, source: "paddle", originalTransactionId: "txn_guest", productId: "studio.glidecut.mac.pro", environment: "production", purchaserEmailHmac: emailHmac("guest@example.com", app.config.emailKey), revoked: false });
    void loadDataKey;
    await fetch(`${url}/v1/purchases/claim-guest`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ email: "guest@example.com" }) });
    const token = emailSender.sent[0].token;
    const completed = await fetch(`${url}/v1/auth/magic/complete`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ token }) });
    const session = await completed.json();
    assert.equal((await app.repository.getPurchase("txn_guest")).accountId, session.accountID);
  } finally {
    server.close();
  }
});

test("L2 guest claim and SIWA revoke are explicit 501 stubs", async () => {
  const app = testApp();
  const { server, url } = await listen(app);
  try {
    assert.equal((await fetch(`${url}/v1/purchases/claim-guest`, { method: "POST", headers: { "content-type": "application/json" }, body: "{}" })).status, 501);
    assert.equal((await fetch(`${url}/v1/auth/apple/revoke`, { method: "POST", headers: { "content-type": "application/json" }, body: "{}" })).status, 404);
  } finally {
    server.close();
  }
});

test("L4 oversized bodies are rejected", async () => {
  const app = testApp();
  const { server, url } = await listen(app);
  try {
    const response = await fetch(`${url}/v1/auth/magic/start`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ email: `${"a".repeat(70_000)}@example.com` })
    });
    assert.equal(response.status, 413);
  } finally {
    server.close();
  }
});

test("account deletion removes personal data and leaves no email tombstone", async () => {
  const app = testApp({ verifyAppleIdentity: async () => ({ sub: "apple-sub", email: "person@example.com" }) });
  const { server, url } = await listen(app);
  try {
    const session = await signIn(url, app);
    const deleted = await fetch(`${url}/v1/account/delete`, { method: "POST", headers: { authorization: `Bearer ${session.accessToken}` } });
    assert.equal(deleted.status, 200);
    const left = await app.repository.inspect();
    assert.equal(left.accounts.size, 0);
    assert.equal(left.emailIndex.size, 0);
  } finally {
    server.close();
  }
});

test("P4-2 Apple refresh tokens and emails are encrypted at rest", async () => {
  const app = testApp({
    verifyAppleIdentity: async (token) => ({ sub: "apple-sub", email: "person@example.com", token }),
    siwaRevoker: {
      ready: true,
      exchange: async () => ({ refreshToken: "apple-refresh-secret", idToken: "exchanged" }),
      revoke: async () => {}
    }
  });
  const { server, url } = await listen(app);
  try {
    const signedIn = await fetch(`${url}/v1/auth/apple`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ identityToken: "identity", authorizationCode: "auth-code" })
    });
    assert.equal(signedIn.status, 200);
    const raw = (await app.repository.inspect()).rawAccounts[0];
    assert.equal(JSON.stringify(raw).includes("apple-refresh-secret"), false);
    assert.equal(JSON.stringify(raw).includes("person@example.com"), false);
    assert.match(raw.appleRefreshCiphertext, /^v1\./);
    assert.equal((await app.repository.findAccountByAppleSub("apple-sub")).appleRefreshToken, "apple-refresh-secret");
  } finally {
    server.close();
  }
});

test("P4-3 SIWA exchange matches sub, failed revoke does not block deletion, notification deletes", async () => {
  let revoked = 0;
  const app = testApp({
    verifyAppleIdentity: async (token) => ({ sub: token === "other" ? "other-sub" : "apple-sub" }),
    verifyAppleSignInNotification: async () => ({ type: "consent-revoked", sub: "apple-sub", payload: { iat: 1 } }),
    siwaRevoker: {
      ready: true,
      exchange: async (code) => {
        assert.equal(code, "auth-code");
        return { refreshToken: "apple-refresh", idToken: "identity" };
      },
      revoke: async () => {
        revoked += 1;
        throw new Error("revoke_failed");
      }
    }
  });
  const { server, url } = await listen(app);
  try {
    const mismatch = await fetch(`${url}/v1/auth/apple`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ identityToken: "identity", authorizationCode: "auth-code" })
    });
    assert.equal(mismatch.status, 200);
    app.config.verifyAppleIdentity = async (token) => ({ sub: token === "other" ? "other-sub" : "apple-sub" });
    app.config.siwaRevoker.exchange = async () => ({ refreshToken: "apple-refresh", idToken: "other" });
    const rejected = await fetch(`${url}/v1/auth/apple`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ identityToken: "identity", authorizationCode: "auth-code" })
    });
    assert.equal(rejected.status, 401);
    app.config.siwaRevoker.exchange = async () => ({ refreshToken: "apple-refresh", idToken: "identity" });

    const session = await (await fetch(`${url}/v1/auth/apple`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ identityToken: "identity", authorizationCode: "auth-code" })
    })).json();
    const deleted = await fetch(`${url}/v1/account/delete`, { method: "POST", headers: { authorization: `Bearer ${session.accessToken}` } });
    assert.equal(deleted.status, 200);
    assert.equal((await app.repository.inspect()).accounts.size, 0);
    assert.equal(revoked, 1);
    assert.equal((await app.repository.dueRevokeRetries()).length, 1);

    app.config.verifyAppleIdentity = async () => ({ sub: "apple-sub" });
    app.config.siwaRevoker.exchange = async () => ({ refreshToken: "apple-refresh", idToken: "identity" });
    await fetch(`${url}/v1/auth/apple`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ identityToken: "identity", authorizationCode: "auth-code" }) });
    const note = await fetch(`${url}/v1/webhooks/apple-signin`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ payload: "signed" }) });
    assert.equal(note.status, 200);
    assert.equal((await app.repository.inspect()).accounts.size, 0);
    assert.equal(await app.repository.hasEvent("apple-signin:apple-sub:consent-revoked:1"), true);
  } finally {
    server.close();
  }
});

test("P4-4 unauthenticated Apple revoke route is gone", async () => {
  const app = testApp({ siwaRevoker: { ready: true, revoke: async () => { throw new Error("should not run"); } } });
  const { server, url } = await listen(app);
  try {
    const response = await fetch(`${url}/v1/auth/apple/revoke`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ token: "stolen" }) });
    assert.equal(response.status, 404);
  } finally {
    server.close();
  }
});

test("P4-5 client-asserted claimGuest is ignored", async () => {
  const { createMemoryEmailSender } = await import("../src/email.js");
  const { emailHmac } = await import("../src/secrets.js");
  const emailSender = createMemoryEmailSender();
  const app = testApp({ emailSender });
  const { server, url } = await listen(app);
  try {
    await app.repository.savePurchase({
      accountId: null,
      source: "paddle",
      originalTransactionId: "txn_guest",
      productId: "studio.glidecut.mac.pro",
      environment: "production",
      purchaserEmailHmac: emailHmac("guest@example.com", app.config.emailKey),
      revoked: false
    });
    await fetch(`${url}/v1/auth/magic/start`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ email: "guest@example.com" }) });
    const token = emailSender.sent[0].token;
    const completed = await fetch(`${url}/v1/auth/magic/complete`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ token, claimGuest: true })
    });
    assert.equal(completed.status, 200);
    assert.equal((await app.repository.getPurchase("txn_guest")).accountId, null);
  } finally {
    server.close();
  }
});

test("P4-6 Resend failures stay generic and do not enumerate accounts", async () => {
  const { createEmailSender } = await import("../src/email.js");
  const sender = createEmailSender({
    apiKey: "test-key",
    fetchImpl: async () => ({ ok: false, status: 500, text: async () => "mailbox person@example.com rejected" })
  });
  const app = testApp({ emailSender: sender });
  const { server, url } = await listen(app);
  try {
    const first = await fetch(`${url}/v1/auth/magic/start`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ email: "person@example.com" }) });
    const second = await fetch(`${url}/v1/auth/magic/start`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ email: "missing@example.com" }) });
    assert.equal(first.status, 200);
    assert.equal(second.status, 200);
    assert.deepEqual(await first.json(), { ok: true });
    assert.deepEqual(await second.json(), { ok: true });
  } finally {
    server.close();
  }
});

test("N4 concurrent refresh of one token does not revoke the family", async () => {
  const app = testApp({ verifyAppleIdentity: async () => ({ sub: "apple-sub" }) });
  const { server, url } = await listen(app);
  try {
    const session = await signIn(url, app);
    const [first, second] = await Promise.all([
      app.repository.rotateRefresh(session.refreshToken),
      app.repository.rotateRefresh(session.refreshToken)
    ]);
    const results = [first, second];
    assert.equal(results.filter((item) => item?.refreshToken).length, 1);
    assert.equal(results.filter((item) => item?.retry).length, 1);
    const winner = results.find((item) => item?.refreshToken);
    const again = await app.repository.rotateRefresh(winner.refreshToken);
    assert.ok(again.refreshToken);
  } finally {
    server.close();
  }
});

test("M5 runtime modules do not create tables", async () => {
  const { readFileSync } = await import("node:fs");
  const { assertNoRuntimeDdl } = await import("../src/persist.js");
  for (const file of ["../src/postgresRepository.js", "../src/rateLimit.js", "../src/server.js", "../src/persist.js"]) {
    assert.equal(assertNoRuntimeDdl(readFileSync(new URL(file, import.meta.url), "utf8")), true, file);
  }
});

test("P4-1 Postgres repositories share normalized writes", { skip: !process.env.DATABASE_URL }, async () => {
  const { readFileSync } = await import("node:fs");
  const { default: pg } = await import("pg");
  const { createPostgresRepository } = await import("../src/postgresRepository.js");
  const { createPostgresRateStore } = await import("../src/rateLimit.js");
  const dataKey = Buffer.alloc(32, 9);
  const admin = new pg.Client({ connectionString: process.env.DATABASE_URL });
  await admin.connect();
  await admin.query("DROP TABLE IF EXISTS siwa_revoke_retries, rate_limits, legacy_grants, webhook_events, purchases, magic_links, refresh_inflight, used_refresh_tokens, sessions, accounts, service_snapshots CASCADE");
  await admin.query(readFileSync(new URL("../schema.sql", import.meta.url), "utf8"));
  const emailKey = Buffer.alloc(32, 10);
  const writer = await createPostgresRepository(process.env.DATABASE_URL, dataKey, emailKey);
  const reader = await createPostgresRepository(process.env.DATABASE_URL, dataKey, emailKey);
  const account = await writer.createAccount({ email: "shared@example.com", appleSub: "shared-sub" });
  await writer.setAppleRefreshToken(account.id, "refresh-secret");
  const seen = await reader.findAccountById(account.id);
  assert.equal(seen.email, "shared@example.com");
  assert.equal(seen.appleRefreshToken, "refresh-secret");
  const raw = await admin.query("SELECT email_ciphertext, apple_refresh_ciphertext FROM accounts WHERE id = $1", [account.id]);
  assert.equal(raw.rows[0].apple_refresh_ciphertext.includes("refresh-secret"), false);
  assert.equal(raw.rows[0].email_ciphertext.includes("shared@example.com"), false);

  const first = await writer.claimLegacy(account.id, "tx-unique", "mas");
  const other = await reader.createAccount({ appleSub: "other-sub" });
  const second = await reader.claimLegacy(other.id, "tx-unique", "mas");
  assert.equal(first.claimed, false);
  assert.equal(second.claimed, true);

  const rates = await createPostgresRateStore(process.env.DATABASE_URL);
  const hits = await Promise.all(Array.from({ length: 8 }, () => rates.hit("same", 3, 60_000)));
  assert.equal(hits.filter(Boolean).length, 3);

  await admin.query(`DO $$ BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'gc_runtime_test') THEN
      CREATE ROLE gc_runtime_test LOGIN PASSWORD 'runtime';
    END IF;
  END $$`);
  await admin.query("GRANT glidecut_entitlements TO gc_runtime_test");
  const runtimeUrl = new URL(process.env.DATABASE_URL);
  runtimeUrl.username = "gc_runtime_test";
  runtimeUrl.password = "runtime";
  const runtime = new pg.Client({ connectionString: runtimeUrl.toString() });
  await runtime.connect();
  await assert.rejects(() => runtime.query("CREATE TABLE should_fail (id int)"), /permission denied|must be owner/i);
  await runtime.query("SELECT count(*) FROM accounts");
  await runtime.end();
  const { assertDmlOnlyRole } = await import("../src/postgresRepository.js");
  await assertDmlOnlyRole(runtimeUrl.toString());
  await assert.rejects(() => assertDmlOnlyRole(process.env.DATABASE_URL), /DML-only/);
  await writer.enqueueRevokeRetry("cipher-a");
  const [claimA, claimB] = await Promise.all([writer.dueRevokeRetries(), reader.dueRevokeRetries()]);
  assert.equal(claimA.length + claimB.length, 1);
  await rates.close();
  await writer.close();
  await reader.close();
  await admin.end();
});

test("R4-1 refund stays revoked on re-attach and clears only on REFUND_REVERSED", async () => {
  const app = testApp({
    verifyAppleIdentity: async () => ({ sub: "apple-sub" }),
    verifyAppleTransaction: async (jws) => ({
      originalTransactionId: "tx-refund",
      bundleId: "studio.glidecut.mac",
      productId: "studio.glidecut.mac.pro",
      revocationDate: jws === "revoked-jws" ? Date.now() : undefined
    }),
    verifyAppleNotification: async (payload) => payload
  });
  const { server, url } = await listen(app);
  try {
    const session = await signIn(url, app);
    const attach = (jws) => fetch(`${url}/v1/purchases/apple`, {
      method: "POST",
      headers: { authorization: `Bearer ${session.accessToken}`, "content-type": "application/json" },
      body: JSON.stringify({ signedTransaction: jws })
    });
    assert.equal((await attach("good-jws")).status, 200);
    const refund = {
      signedPayload: {
        notificationUUID: "refund-1",
        notificationType: "REFUND",
        data: { signedTransactionInfo: "good-jws" }
      }
    };
    assert.equal((await fetch(`${url}/v1/webhooks/apple`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(refund) })).status, 200);
    assert.equal((await app.repository.getPurchase("tx-refund")).revoked, true);
    const again = await attach("good-jws");
    assert.equal(again.status, 200);
    assert.equal((await app.repository.getPurchase("tx-refund")).revoked, true);
    assert.equal((await attach("revoked-jws")).status, 403);
    assert.equal((await app.repository.getPurchase("tx-refund")).revoked, true);
    const reversed = {
      signedPayload: {
        notificationUUID: "refund-2",
        notificationType: "REFUND_REVERSED",
        data: { signedTransactionInfo: "good-jws" }
      }
    };
    assert.equal((await fetch(`${url}/v1/webhooks/apple`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(reversed) })).status, 200);
    assert.equal((await app.repository.getPurchase("tx-refund")).revoked, false);
  } finally {
    server.close();
  }
});

test("R4-6 cron retry requires the CRON_SECRET bearer", async () => {
  let calls = 0;
  const app = testApp({
    cronSecret: "cron-secret",
    siwaRevoker: { ready: true, revoke: async () => { calls += 1; } }
  });
  await app.repository.enqueueRevokeRetry("not-valid");
  const { server, url } = await listen(app);
  try {
    assert.equal((await fetch(`${url}/v1/cron/siwa-revoke-retry`)).status, 401);
    assert.equal((await fetch(`${url}/v1/cron/siwa-revoke-retry`, { headers: { authorization: "Bearer wrong" } })).status, 401);
    const ok = await fetch(`${url}/v1/cron/siwa-revoke-retry`, { headers: { authorization: "Bearer cron-secret" } });
    assert.equal(ok.status, 200);
    assert.equal(calls, 0);
  } finally {
    server.close();
  }
});

test("R4-5 Apple sign-in requires an authorization code", async () => {
  const app = testApp();
  const { server, url } = await listen(app);
  try {
    const response = await fetch(`${url}/v1/auth/apple`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ identityToken: "fake" }) });
    assert.equal(response.status, 400);
  } finally {
    server.close();
  }
});

test("S-1 original buyer can reclaim legacy after account deletion", async () => {
  const app = testApp({
    verifyAppleAppTransaction: async () => ({ bundleId: "studio.glidecut.mac", originalApplicationVersion: "0.2", appTransactionId: "buyer-tx" })
  });
  const { server, url } = await listen(app);
  try {
    const first = await signIn(url, app);
    const claim = (token) => fetch(`${url}/v1/legacy/claim`, { method: "POST", headers: { authorization: `Bearer ${token}`, "content-type": "application/json" }, body: JSON.stringify({ signedAppTransaction: "jws" }) });
    assert.equal((await claim(first.accessToken)).status, 200);
    assert.equal((await fetch(`${url}/v1/account/delete`, { method: "POST", headers: { authorization: `Bearer ${first.accessToken}` } })).status, 200);
    const second = await signIn(url, app);
    assert.equal((await claim(second.accessToken)).status, 200);
    assert.equal(await app.repository.hasLegacy(second.accountID), true);
  } finally {
    server.close();
  }
});

test("separate encryption and email HMAC keys fail closed when equal", async () => {
  const { loadSeparateKeys } = await import("../src/secrets.js");
  const key = Buffer.alloc(32, 3).toString("base64");
  const other = Buffer.alloc(32, 4).toString("base64");
  assert.throws(() => loadSeparateKeys("", other), /GLIDECUT_DATA_KEY/);
  assert.throws(() => loadSeparateKeys(key, ""), /GLIDECUT_EMAIL_HMAC_KEY/);
  assert.throws(() => loadSeparateKeys(key, key), /must differ/);
  assert.equal(loadSeparateKeys(key, other).dataKey.equals(loadSeparateKeys(key, other).emailKey), false);
});

test("R4-4 a replayed refresh token revokes the family immediately", async () => {
  const app = testApp();
  const { server, url } = await listen(app);
  try {
    const session = await signIn(url, app);
    const rotated = await (await fetch(`${url}/v1/entitlements/refresh`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ refreshToken: session.refreshToken }) })).json();
    const replay = await fetch(`${url}/v1/entitlements/refresh`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ refreshToken: session.refreshToken }) });
    assert.equal(replay.status, 401);
    const after = await fetch(`${url}/v1/entitlements/refresh`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ refreshToken: rotated.refreshToken }) });
    assert.equal(after.status, 401);
  } finally {
    server.close();
  }
});
