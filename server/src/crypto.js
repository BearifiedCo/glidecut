import { createHash, createPrivateKey, createPublicKey, randomBytes, sign, verify, timingSafeEqual } from "node:crypto";

export function sha256(value) {
  return createHash("sha256").update(value).digest("hex");
}

export function randomToken(bytes = 32) {
  return randomBytes(bytes).toString("base64url");
}

export function hashToken(token) {
  return sha256(token);
}

export function safeEqual(a, b) {
  const left = Buffer.from(a);
  const right = Buffer.from(b);
  if (left.length !== right.length) return false;
  return timingSafeEqual(left, right);
}

function b64url(data) {
  return Buffer.from(data).toString("base64url");
}

export function signEntitlement({ privateKeyPem, kid, claims }) {
  const header = b64url(JSON.stringify({ alg: "EdDSA", kid, typ: "JWT" }));
  const payload = b64url(JSON.stringify(claims));
  const key = createPrivateKey(privateKeyPem);
  const signature = sign(null, Buffer.from(`${header}.${payload}`), key);
  return `${header}.${payload}.${b64url(signature)}`;
}

export function verifyEntitlement(token, publicKeyPem, { audience, now = Date.now() / 1000 } = {}) {
  const parts = String(token).split(".");
  if (parts.length !== 3) throw new Error("malformed");
  const [headerPart, payloadPart, signaturePart] = parts;
  const header = JSON.parse(Buffer.from(headerPart, "base64url").toString("utf8"));
  const payload = JSON.parse(Buffer.from(payloadPart, "base64url").toString("utf8"));
  if (header.alg !== "EdDSA" || !header.kid) throw new Error("malformed");
  const key = createPublicKey(publicKeyPem);
  const ok = verify(null, Buffer.from(`${headerPart}.${payloadPart}`), key, Buffer.from(signaturePart, "base64url"));
  if (!ok) throw new Error("bad signature");
  if (payload.aud !== audience) throw new Error("audience");
  if (payload.revoked) throw new Error("revoked");
  if (typeof payload.exp !== "number" || payload.exp <= now) throw new Error("expired");
  return { header, payload };
}

export function publicKeyFromPrivate(privateKeyPem) {
  return createPublicKey(createPrivateKey(privateKeyPem)).export({ type: "spki", format: "pem" });
}
