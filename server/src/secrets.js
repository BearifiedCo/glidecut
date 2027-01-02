import { createCipheriv, createDecipheriv, createHmac, randomBytes } from "node:crypto";

const VERSION = "v1";

function loadKey(raw, name) {
  const value = String(raw ?? "").trim();
  if (!value) throw new Error(`${name} is required`);
  const key = Buffer.from(value, "base64");
  if (key.length !== 32) throw new Error(`${name} must be 32 bytes of base64`);
  return key;
}

export function loadDataKey(raw) {
  return loadKey(raw, "GLIDECUT_DATA_KEY");
}

export function loadEmailHmacKey(raw) {
  return loadKey(raw, "GLIDECUT_EMAIL_HMAC_KEY");
}

export function loadSeparateKeys(dataRaw, emailRaw) {
  const dataKey = loadDataKey(dataRaw);
  const emailKey = loadEmailHmacKey(emailRaw);
  if (dataKey.equals(emailKey)) throw new Error("GLIDECUT_DATA_KEY and GLIDECUT_EMAIL_HMAC_KEY must differ");
  return { dataKey, emailKey };
}

export function encryptSecret(plaintext, key) {
  const iv = randomBytes(12);
  const cipher = createCipheriv("aes-256-gcm", key, iv);
  const ciphertext = Buffer.concat([cipher.update(String(plaintext), "utf8"), cipher.final()]);
  const tag = cipher.getAuthTag();
  return `${VERSION}.${iv.toString("base64url")}.${tag.toString("base64url")}.${ciphertext.toString("base64url")}`;
}

export function decryptSecret(payload, key) {
  const [version, ivPart, tagPart, dataPart] = String(payload ?? "").split(".");
  if (version !== VERSION || !ivPart || !tagPart || !dataPart) throw new Error("ciphertext");
  const decipher = createDecipheriv("aes-256-gcm", key, Buffer.from(ivPart, "base64url"));
  decipher.setAuthTag(Buffer.from(tagPart, "base64url"));
  return Buffer.concat([decipher.update(Buffer.from(dataPart, "base64url")), decipher.final()]).toString("utf8");
}

export function emailHmac(email, key) {
  return createHmac("sha256", key).update(String(email).trim().toLowerCase()).digest("hex");
}
