import { randomUUID } from "node:crypto";
import { hashToken, randomToken } from "./crypto.js";

const ACCESS_TTL_MS = 15 * 60 * 1000;
const REFRESH_TTL_MS = 30 * 24 * 60 * 60 * 1000;

export function createMemoryStore() {
  return {
    accounts: new Map(),
    emailIndex: new Map(),
    appleIndex: new Map(),
    sessions: new Map(),
    access: new Map(),
    usedRefresh: new Map(),
    magic: new Map(),
    purchases: new Map(),
    events: new Set(),
    legacy: new Map(),
    legacyByTransaction: new Map()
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

export function issueSession(store, accountId) {
  const refreshToken = randomToken();
  const accessToken = randomToken();
  const session = {
    id: randomUUID(),
    familyId: randomUUID(),
    accountId,
    refreshHash: hashToken(refreshToken),
    accessHash: hashToken(accessToken),
    refreshExpiresAt: Date.now() + REFRESH_TTL_MS,
    accessExpiresAt: Date.now() + ACCESS_TTL_MS,
    revoked: false
  };
  store.sessions.set(session.refreshHash, session);
  store.access.set(session.accessHash, session);
  return { refreshToken, accessToken, session };
}

export function accountFromAccess(store, accessToken) {
  const session = store.access.get(hashToken(accessToken));
  if (!session || session.revoked || session.accessExpiresAt < Date.now()) return null;
  return store.accounts.get(session.accountId) ?? null;
}

export function rotateSession(store, refreshToken) {
  const hash = hashToken(refreshToken);
  if (store.usedRefresh.has(hash)) {
    const familyId = store.usedRefresh.get(hash);
    revokeFamily(store, familyId);
    return { reused: true };
  }
  const current = store.sessions.get(hash);
  if (!current || current.revoked || current.refreshExpiresAt < Date.now()) return null;
  store.sessions.delete(current.refreshHash);
  store.access.delete(current.accessHash);
  store.usedRefresh.set(current.refreshHash, current.familyId);
  const next = issueSession(store, current.accountId);
  next.session.familyId = current.familyId;
  return next;
}

export function revokeAccess(store, accessToken) {
  const session = store.access.get(hashToken(accessToken));
  if (!session) return false;
  revokeFamily(store, session.familyId);
  return true;
}

export function revokeFamily(store, familyId) {
  for (const [hash, session] of store.sessions) {
    if (session.familyId === familyId) {
      session.revoked = true;
      store.sessions.delete(hash);
      store.access.delete(session.accessHash);
    }
  }
}

export function deleteAccount(store, accountId) {
  const account = store.accounts.get(accountId);
  if (!account) return;
  if (account.email) store.emailIndex.delete(account.email.toLowerCase());
  if (account.appleSub) store.appleIndex.delete(account.appleSub);
  for (const session of [...store.sessions.values()]) {
    if (session.accountId === accountId) revokeFamily(store, session.familyId);
  }
  const grant = store.legacy.get(accountId);
  if (grant?.transactionId) store.legacyByTransaction.delete(grant.transactionId);
  store.legacy.delete(accountId);
  for (const purchase of store.purchases.values()) {
    if (purchase.accountId === accountId) purchase.accountId = null;
  }
  store.accounts.delete(accountId);
}
