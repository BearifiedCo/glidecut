import { Environment, SignedDataVerifier } from "@apple/app-store-server-library";
import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";

export function loadAppleRoots(dir) {
  if (!dir) return [];
  return readdirSync(dir)
    .filter((name) => name.endsWith(".cer") || name.endsWith(".der"))
    .map((name) => readFileSync(join(dir, name)));
}

export function createAppleVerifiers({ bundleId, appAppleId, roots }) {
  const make = (environment) => new SignedDataVerifier(
    roots,
    true,
    environment,
    bundleId,
    appAppleId
  );
  return {
    production: make(Environment.PRODUCTION),
    sandbox: make(Environment.SANDBOX)
  };
}

/// Production backends accept sandbox transactions because App Review buys in sandbox.
export async function verifyAppleTransaction(verifiers, signedTransaction) {
  try {
    return await verifiers.production.verifyAndDecodeTransaction(signedTransaction);
  } catch {
    return await verifiers.sandbox.verifyAndDecodeTransaction(signedTransaction);
  }
}

export async function verifyAppleNotification(verifiers, signedPayload) {
  try {
    return await verifiers.production.verifyAndDecodeNotification(signedPayload);
  } catch {
    return await verifiers.sandbox.verifyAndDecodeNotification(signedPayload);
  }
}

export async function verifyAppleAppTransaction(verifiers, signedAppTransaction) {
  try {
    return await verifiers.production.verifyAndDecodeAppTransaction(signedAppTransaction);
  } catch {
    return await verifiers.sandbox.verifyAndDecodeAppTransaction(signedAppTransaction);
  }
}

export function assertApplePurchase(decoded, { bundleId, productId }) {
  if (decoded.bundleId !== bundleId) throw new Error("bundle");
  if (decoded.productId !== productId) throw new Error("product");
  if (!decoded.originalTransactionId) throw new Error("transaction");
  return decoded;
}
