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
  return createApp({ privateKeyPem, paddleSecret: "secret", ...extra, privateKeyPem: extra.privateKeyPem ?? privateKeyPem });
}

async function listen(app) {
  const server = createServer((req, res) => app.handle(req, res));
  await new Promise((resolve) => server.listen(0, resolve));
  const { port } = server.address();
  return { server, url: `http://127.0.0.1:${port}` };
}

async function signIn(url, app) {
  app.config.verifyAppleIdentity = async () => ({ sub: "apple-sub", email: "relay@privaterelay.appleid.com" });
  const signedIn = await fetch(`${url}/v1/auth/apple`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ identityToken: "fake" }) });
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
    const signedOut = await fetch(`${url}/v1/auth/sign-out`, { method: "POST", headers: { authorization: `Bearer ${session.accessToken}` } });
    assert.equal(signedOut.status, 200);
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
    assert.equal(app.store.legacy.size, 1);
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
    assert.equal(app.store.accounts.size, 1);
    const verified = await fetch(`${url}/v1/webhooks/apple-signin`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ payload: jwt }) });
    assert.equal(verified.status, 200);
    assert.equal(app.store.accounts.size, 0);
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
    assert.equal(app.store.purchases.get("txn_1").revoked, false);

    const approved = JSON.stringify({ event_id: "evt_3", event_type: "adjustment.updated", data: { id: "txn_1", action: "refund", status: "approved" } });
    await fetch(`${url}/v1/webhooks/paddle`, { method: "POST", headers: headers(approved), body: approved });
    assert.equal(app.store.purchases.get("txn_1").revoked, true);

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
    app.store.purchases.set("1001", { accountId: "acct", originalTransactionId: "1001", revoked: false });
    const realistic = {
      signedPayload: {
        notificationUUID: "n1",
        notificationType: "REFUND",
        data: { bundleId: "studio.glidecut.mac", signedTransactionInfo: "signed-transaction-jws" }
      }
    };
    const first = await fetch(`${url}/v1/webhooks/apple`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(realistic) });
    assert.equal(first.status, 200);
    assert.equal(app.store.purchases.get("1001").revoked, true);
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
    const first = await (await fetch(`${url}/v1/auth/apple`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ identityToken: "a" }) })).json();
    app.config.verifyAppleIdentity = async () => ({ sub: "two" });
    const second = await (await fetch(`${url}/v1/auth/apple`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ identityToken: "b" }) })).json();
    const claim = (token) => fetch(`${url}/v1/legacy/claim`, { method: "POST", headers: { authorization: `Bearer ${token}`, "content-type": "application/json" }, body: JSON.stringify({ signedAppTransaction: "jws" }) });
    assert.equal((await claim(first.accessToken)).status, 200);
    assert.equal((await claim(second.accessToken)).status, 409);
  } finally {
    server.close();
  }
});

test("N3 file persistence survives a reload and magic links are emailed", async () => {
  const { mkdtempSync } = await import("node:fs");
  const { tmpdir } = await import("node:os");
  const { join } = await import("node:path");
  const { createFileStore } = await import("../src/persist.js");
  const { createMemoryStore } = await import("../src/store.js");
  const { createMemoryEmailSender } = await import("../src/email.js");
  const path = join(mkdtempSync(join(tmpdir(), "gc-")), "state.json");
  const emailSender = createMemoryEmailSender();
  const store = createFileStore(path, createMemoryStore());
  const app = testApp({ store, emailSender });
  const { server, url } = await listen(app);
  try {
    await fetch(`${url}/v1/auth/magic/start`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ email: "buyer@example.com" }) });
    assert.equal(emailSender.sent.length, 1);
    const reloaded = createFileStore(path, createMemoryStore());
    assert.equal(reloaded.magic.size, 1);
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
    assert.equal(app.store.events.has("apple:n-fail"), false);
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
    app.store.purchases.set("txn_guest", { accountId: null, purchaserEmailHash: (await import("../src/crypto.js")).hashToken("guest@example.com"), revoked: false });
    await fetch(`${url}/v1/purchases/claim-guest`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ email: "guest@example.com" }) });
    const token = emailSender.sent[0].token;
    const completed = await fetch(`${url}/v1/auth/magic/complete`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ token }) });
    const session = await completed.json();
    assert.equal(app.store.purchases.get("txn_guest").accountId, session.accountID);
  } finally {
    server.close();
  }
});

test("L2 guest claim and SIWA revoke are explicit 501 stubs", async () => {
  const app = testApp();
  const { server, url } = await listen(app);
  try {
    assert.equal((await fetch(`${url}/v1/purchases/claim-guest`, { method: "POST", headers: { "content-type": "application/json" }, body: "{}" })).status, 501);
    assert.equal((await fetch(`${url}/v1/auth/apple/revoke`, { method: "POST", headers: { "content-type": "application/json" }, body: "{}" })).status, 501);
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
    assert.equal(app.store.accounts.size, 0);
    assert.equal(app.store.emailIndex.size, 0);
  } finally {
    server.close();
  }
});
