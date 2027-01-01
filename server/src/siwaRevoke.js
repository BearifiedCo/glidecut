import { createPrivateKey, sign } from "node:crypto";

function clientSecret({ teamId, clientId, keyId, privateKeyPem }) {
  const now = Math.floor(Date.now() / 1000);
  const header = Buffer.from(JSON.stringify({ alg: "ES256", kid: keyId })).toString("base64url");
  const payload = Buffer.from(JSON.stringify({
    iss: teamId,
    iat: now,
    exp: now + 300,
    aud: "https://appleid.apple.com",
    sub: clientId
  })).toString("base64url");
  const key = createPrivateKey(privateKeyPem);
  const signature = sign("sha256", Buffer.from(`${header}.${payload}`), { key, dsaEncoding: "ieee-p1363" });
  return `${header}.${payload}.${signature.toString("base64url")}`;
}

export function createSiwaRevoker(config, fetchImpl = fetch) {
  const ready = config.teamId && config.clientId && config.keyId && config.privateKeyPem;
  return {
    ready: Boolean(ready),
    async revoke(token) {
      if (!ready) {
        const error = new Error("unconfigured");
        error.status = 501;
        throw error;
      }
      const body = new URLSearchParams({
        client_id: config.clientId,
        client_secret: clientSecret(config),
        token,
        token_type_hint: "refresh_token"
      });
      const response = await fetchImpl("https://appleid.apple.com/auth/revoke", {
        method: "POST",
        headers: { "content-type": "application/x-www-form-urlencoded" },
        body
      });
      if (!response.ok) throw new Error("revoke_failed");
    }
  };
}
