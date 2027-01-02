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
  const ready = Boolean(config.teamId && config.clientId && config.keyId && config.privateKeyPem);
  async function appleForm(path, fields) {
    const body = new URLSearchParams({
      client_id: config.clientId,
      client_secret: clientSecret(config),
      ...fields
    });
    return fetchImpl(`https://appleid.apple.com${path}`, {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded" },
      body
    });
  }
  return {
    ready,
    async exchange(code) {
      if (!ready) {
        const error = new Error("unconfigured");
        error.status = 501;
        throw error;
      }
      const response = await appleForm("/auth/token", {
        code,
        grant_type: "authorization_code"
      });
      if (!response.ok) throw new Error("exchange_failed");
      const json = await response.json();
      if (!json.refresh_token || !json.id_token) throw new Error("exchange_failed");
      return { refreshToken: json.refresh_token, idToken: json.id_token };
    },
    async revoke(token) {
      if (!ready) {
        const error = new Error("unconfigured");
        error.status = 501;
        throw error;
      }
      const response = await appleForm("/auth/revoke", {
        token,
        token_type_hint: "refresh_token"
      });
      if (!response.ok) throw new Error("revoke_failed");
    }
  };
}
