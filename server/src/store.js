import { randomUUID } from "node:crypto";
import { hashToken, randomToken } from "./crypto.js";

export function createMemoryStore() {
  return {
    accounts: new Map(),
    emailIndex: new Map(),
    appleIndex: new Map(),
    sessions: new Map(),
    magic: new Map(),
    purchases: new Map(),
    events: new Set(),
    legacy: new Map(),
    rate: new Map()
  };
}

export function createAccount(store, { email = null, appleSub = null } = {}) {
  const id = randomUUID();
  const account = { id, email, appleSub, createdAt: Date.now() };
  store.accounts.set(id, account);
  if (email) store.emailIndex.set(email.toLowerCase(), id);
  if (appleSub) store.appleIndex.set(appleSub, id);
  return account;
}

export function issueSession(store, accountId, ttlMs = 30 * 24 * 60 * 60 * 1000) {
  const refreshToken = randomToken();
  const session = {
    id: randomUUID(),
    accountId,
    refreshHash: hashToken(refreshToken),
    expiresAt: Date.now() + ttlMs
  };
  store.sessions.set(session.refreshHash, session);
  return { refreshToken, session };
}

export function rotateSession(store, refreshToken) {
  const current = store.sessions.get(hashToken(refreshToken));
  if (!current || current.expiresAt < Date.now()) return null;
  store.sessions.delete(current.refreshHash);
  return issueSession(store, current.accountId);
}

export function deleteAccount(store, accountId) {
  const account = store.accounts.get(accountId);
  if (!account) return;
  if (account.email) store.emailIndex.delete(account.email.toLowerCase());
  if (account.appleSub) store.appleIndex.delete(account.appleSub);
  for (const [hash, session] of store.sessions) {
    if (session.accountId === accountId) store.sessions.delete(hash);
  }
  store.legacy.delete(accountId);
  for (const purchase of store.purchases.values()) {
    if (purchase.accountId === accountId) purchase.accountId = null;
  }
  store.accounts.delete(accountId);
}

export function hitRateLimit(store, key, limit, windowMs) {
  const now = Date.now();
  const bucket = store.rate.get(key) ?? [];
  const recent = bucket.filter((stamp) => now - stamp < windowMs);
  if (recent.length >= limit) {
    store.rate.set(key, recent);
    return false;
  }
  recent.push(now);
  store.rate.set(key, recent);
  return true;
}
