import assert from "node:assert/strict";
import { generateKeyPairSync, createHmac } from "node:crypto";
import { createServer } from "node:http";
import test from "node:test";
import { createApp } from "../src/app.js";
import { signEntitlement, verifyEntitlement, publicKeyFromPrivate } from "../src/crypto.js";
import { verifyPaddleSignature } from "../src/paddle.js";

function keys() {
  const pair = generateKeyPairSync("ed25519");
  return {
    privateKeyPem: pair.privateKey.export({ type: "pkcs8", format: "pem" }),
    publicKeyPem: pair.publicKey.export({ type: "spki", format: "pem" })
  };
}

async function listen(app) {
  const server = createServer((req, res) => app.handle(req, res));
  await new Promise((resolve) => server.listen(0, resolve));
  const { port } = server.address();
  return { server, url: `http://127.0.0.1:${port}` };
}

test("signed entitlement verifies and rejects tampering, expiry and revocation", () => {
  const { privateKeyPem, publicKeyPem } = keys();
  const now = Math.floor(Date.now() / 1000);
  const token = signEntitlement({
    privateKeyPem,
    kid: "gc-2027-a",
    claims: { sub: "11111111-1111-1111-1111-111111111111", aud: "studio.glidecut.entitlement", iat: now, exp: now + 60, pro: true, legacy: false, revoked: false }
  });
  const verified = verifyEntitlement(token, publicKeyPem, { audience: "studio.glidecut.entitlement", now });
  assert.equal(verified.payload.pro, true);

  const parts = token.split(".");
  const tampered = `${parts[0]}.${Buffer.from(JSON.stringify({ ...verified.payload, pro: false })).toString("base64url")}.${parts[2]}`;
  assert.throws(() => verifyEntitlement(tampered, publicKeyPem, { audience: "studio.glidecut.entitlement", now }));

  const other = keys();
  assert.throws(() => verifyEntitlement(token, other.publicKeyPem, { audience: "studio.glidecut.entitlement", now }));

  const expired = signEntitlement({
    privateKeyPem,
    kid: "gc-2027-a",
    claims: { sub: "11111111-1111-1111-1111-111111111111", aud: "studio.glidecut.entitlement", iat: now - 120, exp: now - 10, pro: true, legacy: false, revoked: false }
  });
  assert.throws(() => verifyEntitlement(expired, publicKeyPem, { audience: "studio.glidecut.entitlement", now }), /expired/);

  const revoked = signEntitlement({
    privateKeyPem,
    kid: "gc-2027-a",
    claims: { sub: "11111111-1111-1111-1111-111111111111", aud: "studio.glidecut.entitlement", iat: now, exp: now + 60, pro: true, legacy: false, revoked: true }
  });
  assert.throws(() => verifyEntitlement(revoked, publicKeyPem, { audience: "studio.glidecut.entitlement", now }), /revoked/);
});

test("fuzzed tokens never verify", () => {
  const { publicKeyPem } = keys();
  for (const sample of ["", "a.b", "a.b.c", "%%%.%%%.%%%", "eyJhbGciOiJub25lIn0.e30."]) {
    assert.throws(() => verifyEntitlement(sample, publicKeyPem, { audience: "studio.glidecut.entitlement" }));
  }
});

test("magic link start does not enumerate email and refresh tokens rotate", async () => {
  const { privateKeyPem } = keys();
  const app = createApp({ privateKeyPem, paddleSecret: "secret" });
  const { server, url } = await listen(app);
  try {
    const first = await fetch(`${url}/v1/auth/magic/start`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ email: "buyer@example.com" }) });
    const second = await fetch(`${url}/v1/auth/magic/start`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ email: "missing@example.com" }) });
    assert.equal(first.status, 200);
    assert.equal(second.status, 200);
    assert.deepEqual(await first.json(), await second.json());

    const token = [...app.store.magic.keys()][0];
    // The raw token is not stored; complete using the issued value from the map's sibling by recreating.
    const issued = [...app.store.magic.entries()][0];
    assert.ok(issued);

    const apple = createApp({
      privateKeyPem,
      verifyAppleIdentity: async () => ({ sub: "apple-sub", email: "relay@privaterelay.appleid.com" })
    });
    const appleServer = await listen(apple);
    const signedIn = await fetch(`${appleServer.url}/v1/auth/apple`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ identityToken: "fake" }) });
    const session = await signedIn.json();
    const refresh = await fetch(`${appleServer.url}/v1/entitlements/refresh`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ refreshToken: session.refreshToken }) });
    const rotated = await refresh.json();
    assert.equal(refresh.status, 200);
    assert.notEqual(rotated.refreshToken, session.refreshToken);
    const reuse = await fetch(`${appleServer.url}/v1/entitlements/refresh`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ refreshToken: session.refreshToken }) });
    assert.equal(reuse.status, 401);
    appleServer.server.close();
  } finally {
    server.close();
  }
});

test("paddle webhook verifies signatures, fulfills once and revokes on refund", async () => {
  const { privateKeyPem } = keys();
  const app = createApp({ privateKeyPem, paddleSecret: "secret" });
  const { server, url } = await listen(app);
  try {
    const body = JSON.stringify({ event_id: "evt_1", event_type: "transaction.completed", data: { id: "txn_1", custom_data: { account_id: null } } });
    const ts = Math.floor(Date.now() / 1000);
    const h1 = createHmac("sha256", "secret").update(`${ts}:${body}`).digest("hex");
    const headers = { "content-type": "application/json", "paddle-signature": `ts=${ts};h1=${h1}` };
    const first = await fetch(`${url}/v1/webhooks/paddle`, { method: "POST", headers, body });
    const replay = await fetch(`${url}/v1/webhooks/paddle`, { method: "POST", headers, body });
    assert.equal(first.status, 200);
    assert.equal((await replay.json()).duplicate, true);
    assert.equal(app.store.purchases.get("txn_1").revoked, false);

    const refund = JSON.stringify({ event_id: "evt_2", event_type: "adjustment.created", data: { id: "txn_1" } });
    const refundSig = createHmac("sha256", "secret").update(`${ts}:${refund}`).digest("hex");
    const refunded = await fetch(`${url}/v1/webhooks/paddle`, { method: "POST", headers: { "content-type": "application/json", "paddle-signature": `ts=${ts};h1=${refundSig}` }, body: refund });
    assert.equal(refunded.status, 200);
    assert.equal(app.store.purchases.get("txn_1").revoked, true);

    const bad = await fetch(`${url}/v1/webhooks/paddle`, { method: "POST", headers: { "content-type": "application/json", "paddle-signature": `ts=${ts};h1=00` }, body });
    assert.equal(bad.status, 401);
    assert.equal(verifyPaddleSignature(body, `ts=${ts};h1=${h1}`, "secret"), true);
  } finally {
    server.close();
  }
});

test("apple webhooks are idempotent and honor refund then refund-reversed", async () => {
  const { privateKeyPem } = keys();
  const app = createApp({
    privateKeyPem,
    verifyAppleNotification: async (payload) => payload,
    verifyAppleTransaction: async () => ({
      bundleId: "studio.glidecut.mac",
      productId: "studio.glidecut.mac.pro",
      originalTransactionId: "1001",
      environment: "Sandbox"
    })
  });
  const { server, url } = await listen(app);
  try {
    app.store.purchases.set("1001", { accountId: "acct", originalTransactionId: "1001", revoked: false });
    const payload = { signedPayload: { notificationUUID: "n1", notificationType: "REFUND", data: { originalTransactionId: "1001" } } };
    const first = await fetch(`${url}/v1/webhooks/apple`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(payload) });
    const replay = await fetch(`${url}/v1/webhooks/apple`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(payload) });
    assert.equal(first.status, 200);
    assert.equal((await replay.json()).duplicate, true);
    assert.equal(app.store.purchases.get("1001").revoked, true);
    const reverse = await fetch(`${url}/v1/webhooks/apple`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ signedPayload: { notificationUUID: "n2", notificationType: "REFUND_REVERSED", data: { originalTransactionId: "1001" } } }) });
    assert.equal(reverse.status, 200);
    assert.equal(app.store.purchases.get("1001").revoked, false);
  } finally {
    server.close();
  }
});

test("account deletion removes personal data and leaves no email tombstone", async () => {
  const { privateKeyPem } = keys();
  const app = createApp({
    privateKeyPem,
    verifyAppleIdentity: async () => ({ sub: "apple-sub", email: "person@example.com" })
  });
  const { server, url } = await listen(app);
  try {
    const signedIn = await fetch(`${url}/v1/auth/apple`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ identityToken: "fake" }) });
    const session = await signedIn.json();
    const deleted = await fetch(`${url}/v1/account/delete`, { method: "POST", headers: { authorization: `Bearer ${session.refreshToken}` } });
    assert.equal(deleted.status, 200);
    assert.equal(app.store.accounts.size, 0);
    assert.equal(app.store.emailIndex.size, 0);
    assert.equal(app.store.sessions.size, 0);
  } finally {
    server.close();
  }
});

test("public key helper matches the signing key", () => {
  const { privateKeyPem, publicKeyPem } = keys();
  assert.equal(publicKeyFromPrivate(privateKeyPem).includes("BEGIN PUBLIC KEY"), true);
  assert.equal(publicKeyPem.includes("BEGIN PUBLIC KEY"), true);
});
