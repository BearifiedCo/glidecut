import { createPublicKey, verify } from "node:crypto";

const APPLE_ISS = "https://appleid.apple.com";
const APPLE_JWKS = "https://appleid.apple.com/auth/keys";

export function createAppleSignInVerifier({ audience, getJwks } = {}) {
  async function jwks() {
    if (getJwks) return getJwks();
    const response = await fetch(APPLE_JWKS);
    if (!response.ok) throw new Error("jwks");
    return response.json();
  }

  async function verifyJWT(token) {
    const parts = String(token ?? "").split(".");
    if (parts.length !== 3) throw new Error("malformed");
    const header = JSON.parse(Buffer.from(parts[0], "base64url").toString("utf8"));
    const payload = JSON.parse(Buffer.from(parts[1], "base64url").toString("utf8"));
    if (header.alg !== "RS256" || !header.kid) throw new Error("alg");
    const keys = await jwks();
    const jwk = (keys.keys ?? []).find((key) => key.kid === header.kid);
    if (!jwk) throw new Error("kid");
    const key = createPublicKey({ key: jwk, format: "jwk" });
    const ok = verify("RSA-SHA256", Buffer.from(`${parts[0]}.${parts[1]}`), key, Buffer.from(parts[2], "base64url"));
    if (!ok) throw new Error("signature");
    if (payload.iss !== APPLE_ISS) throw new Error("iss");
    const aud = Array.isArray(payload.aud) ? payload.aud : [payload.aud];
    if (!aud.includes(audience)) throw new Error("aud");
    if (typeof payload.exp !== "number" || payload.exp <= Date.now() / 1000) throw new Error("exp");
    return payload;
  }

  return {
    verifyIdentity: verifyJWT,
    async verifyNotification(token) {
      const payload = await verifyJWT(token);
      const events = typeof payload.events === "string" ? JSON.parse(payload.events) : payload.events;
      if (!events?.type || !events?.sub) throw new Error("events");
      return { type: events.type, sub: events.sub, payload };
    }
  };
}
