import { loadAppleRoots, createAppleVerifiers, verifyAppleAppTransaction, verifyAppleNotification, verifyAppleTransaction } from "./apple.js";
import { createAppleSignInVerifier } from "./appleSignIn.js";

const REQUIRED = [
  "GLIDECUT_ED25519_PRIVATE_KEY",
  "GLIDECUT_TOKEN_KID",
  "PADDLE_WEBHOOK_SECRET",
  "APPLE_ROOT_CERTS_DIR",
  "APPLE_APP_APPLE_ID",
  "APPLE_SIGNIN_CLIENT_ID",
  "DATABASE_URL",
  "EMAIL_API_KEY",
  "GLIDECUT_DATA_KEY",
  "GLIDECUT_EMAIL_HMAC_KEY",
  "CRON_SECRET"
];

export function loadProductionConfig(env = process.env) {
  const missing = REQUIRED.filter((key) => !String(env[key] ?? "").trim());
  if (missing.length) {
    throw new Error(`Missing required production config: ${missing.join(", ")}`);
  }
  const bundleId = env.GLIDECUT_BUNDLE_ID || "studio.glidecut.mac";
  const roots = loadAppleRoots(env.APPLE_ROOT_CERTS_DIR);
  if (!roots.length) throw new Error("APPLE_ROOT_CERTS_DIR contains no Apple root certificates");
  const verifiers = createAppleVerifiers({
    bundleId,
    appAppleId: Number(env.APPLE_APP_APPLE_ID),
    roots
  });
  const appleSignIn = createAppleSignInVerifier({ audience: env.APPLE_SIGNIN_CLIENT_ID });
  return {
    privateKeyPem: env.GLIDECUT_ED25519_PRIVATE_KEY,
    kid: env.GLIDECUT_TOKEN_KID,
    paddleSecret: env.PADDLE_WEBHOOK_SECRET,
    audience: bundleId,
    bundleId,
    productId: env.GLIDECUT_PRODUCT_ID || "studio.glidecut.mac.pro",
    databaseUrl: env.DATABASE_URL,
    emailApiKey: env.EMAIL_API_KEY,
    dataKey: env.GLIDECUT_DATA_KEY,
    emailKey: env.GLIDECUT_EMAIL_HMAC_KEY,
    cronSecret: env.CRON_SECRET,
    verifyAppleTransaction: (jws) => verifyAppleTransaction(verifiers, jws),
    verifyAppleNotification: (jws) => verifyAppleNotification(verifiers, jws),
    verifyAppleAppTransaction: (jws) => verifyAppleAppTransaction(verifiers, jws),
    verifyAppleIdentity: (token) => appleSignIn.verifyIdentity(token),
    verifyAppleSignInNotification: (token) => appleSignIn.verifyNotification(token)
  };
}
