import { randomUUID } from "node:crypto";
import { hashToken, randomToken } from "./crypto.js";
import { decryptSecret, emailHmac, encryptSecret } from "./secrets.js";

const ACCESS_TTL_MS = 15 * 60 * 1000;
const REFRESH_TTL_MS = 30 * 24 * 60 * 60 * 1000;

export function createMemoryRepository(dataKey, emailKey = dataKey) {
  const state = {
    accounts: new Map(),
    emailIndex: new Map(),
    appleIndex: new Map(),
    sessionsByRefresh: new Map(),
    sessionsByAccess: new Map(),
    usedRefresh: new Map(),
    magic: new Map(),
    purchases: new Map(),
    events: new Set(),
    legacy: new Map(),
    legacyByTransaction: new Map(),
    revokeRetries: new Map(),
    inflight: new Map()
  };
  let chain = Promise.resolve();

  function locked(fn) {
    const run = chain.then(fn, fn);
    chain = run.then(() => undefined, () => undefined);
    return run;
  }

  function accountView(row) {
    if (!row) return null;
    return {
      id: row.id,
      email: row.emailCiphertext ? decryptSecret(row.emailCiphertext, dataKey) : null,
      appleSub: row.appleSub,
      appleRefreshToken: row.appleRefreshCiphertext ? decryptSecret(row.appleRefreshCiphertext, dataKey) : null
    };
  }

  const repo = {
    kind: "memory",
    async withTransaction(fn) {
      return fn(repo);
    },
    async locked(fn) {
      return locked(fn);
    },
    async findAccountById(id) {
      return accountView(state.accounts.get(id));
    },
    async findAccountByEmail(email) {
      const id = state.emailIndex.get(emailHmac(email, emailKey));
      return id ? accountView(state.accounts.get(id)) : null;
    },
    async findAccountByAppleSub(sub) {
      const id = state.appleIndex.get(sub);
      return id ? accountView(state.accounts.get(id)) : null;
    },
    async createAccount({ email = null, appleSub = null }) {
      const id = randomUUID();
      const row = {
        id,
        emailHmac: email ? emailHmac(email, emailKey) : null,
        emailCiphertext: email ? encryptSecret(email, dataKey) : null,
        appleSub,
        appleRefreshCiphertext: null
      };
      state.accounts.set(id, row);
      if (row.emailHmac) state.emailIndex.set(row.emailHmac, id);
      if (appleSub) state.appleIndex.set(appleSub, id);
      return accountView(row);
    },
    async setAppleRefreshToken(accountId, token) {
      const row = state.accounts.get(accountId);
      if (!row) return;
      row.appleRefreshCiphertext = token ? encryptSecret(token, dataKey) : null;
    },
    async deleteAccount(accountId) {
      const row = state.accounts.get(accountId);
      if (!row) return;
      if (row.emailHmac) state.emailIndex.delete(row.emailHmac);
      if (row.appleSub) state.appleIndex.delete(row.appleSub);
      for (const session of [...state.sessionsByRefresh.values()]) {
        if (session.accountId === accountId) {
          state.sessionsByRefresh.delete(session.refreshHash);
          state.sessionsByAccess.delete(session.accessHash);
        }
      }
      const grant = state.legacy.get(accountId);
      if (grant) state.legacyByTransaction.set(grant.transactionId, null);
      state.legacy.delete(accountId);
      for (const purchase of state.purchases.values()) {
        if (purchase.accountId === accountId) purchase.accountId = null;
      }
      state.accounts.delete(accountId);
    },
    async issueSession(accountId, familyId = randomUUID()) {
      const refreshToken = randomToken();
      const accessToken = randomToken();
      const session = {
        id: randomUUID(),
        familyId,
        accountId,
        refreshHash: hashToken(refreshToken),
        accessHash: hashToken(accessToken),
        refreshExpiresAt: Date.now() + REFRESH_TTL_MS,
        accessExpiresAt: Date.now() + ACCESS_TTL_MS,
        revoked: false
      };
      state.sessionsByRefresh.set(session.refreshHash, session);
      state.sessionsByAccess.set(session.accessHash, session);
      return { refreshToken, accessToken, session };
    },
    async accountFromAccess(accessToken) {
      const session = state.sessionsByAccess.get(hashToken(accessToken));
      if (!session || session.revoked || session.accessExpiresAt < Date.now()) return null;
      return accountView(state.accounts.get(session.accountId));
    },
    async rotateRefresh(refreshToken) {
      const hash = hashToken(refreshToken);
      if (state.inflight.has(hash)) {
        await state.inflight.get(hash);
        return { retry: true };
      }
      let release;
      state.inflight.set(hash, new Promise((resolve) => { release = resolve; }));
      try {
        return await locked(async () => {
          const used = state.usedRefresh.get(hash);
          if (used) {
            repo.revokeFamilySync(used.familyId);
            return { reused: true };
          }
          const current = state.sessionsByRefresh.get(hash);
          if (!current || current.revoked || current.refreshExpiresAt < Date.now()) return null;
          state.sessionsByRefresh.delete(current.refreshHash);
          state.sessionsByAccess.delete(current.accessHash);
          state.usedRefresh.set(current.refreshHash, { familyId: current.familyId, usedAt: Date.now() });
          return repo.issueSession(current.accountId, current.familyId);
        });
      } finally {
        state.inflight.delete(hash);
        release();
      }
    },
    revokeFamilySync(familyId) {
      for (const session of [...state.sessionsByRefresh.values()]) {
        if (session.familyId === familyId) {
          state.sessionsByRefresh.delete(session.refreshHash);
          state.sessionsByAccess.delete(session.accessHash);
        }
      }
    },
    async revokeRefresh(refreshToken) {
      const hash = hashToken(refreshToken);
      const current = state.sessionsByRefresh.get(hash);
      const familyId = current?.familyId ?? state.usedRefresh.get(hash)?.familyId;
      if (!familyId) return false;
      repo.revokeFamilySync(familyId);
      return true;
    },
    async revokeAccess(accessToken) {
      const session = state.sessionsByAccess.get(hashToken(accessToken));
      if (!session) return false;
      repo.revokeFamilySync(session.familyId);
      return true;
    },
    async putMagicLink(tokenHash, record) {
      state.magic.set(tokenHash, record);
    },
    async takeMagicLink(tokenHash) {
      const record = state.magic.get(tokenHash);
      if (!record || record.expiresAt < Date.now()) return null;
      state.magic.delete(tokenHash);
      return record;
    },
    async getPurchase(transactionId) {
      return state.purchases.get(transactionId) ?? null;
    },
    async savePurchase(purchase) {
      const existing = state.purchases.get(purchase.originalTransactionId);
      state.purchases.set(purchase.originalTransactionId, {
        ...purchase,
        accountId: purchase.accountId ?? existing?.accountId ?? null,
        revoked: Boolean(existing?.revoked) || Boolean(purchase.revoked)
      });
    },
    async attachPurchase(purchase) {
      const existing = state.purchases.get(purchase.originalTransactionId);
      if (existing?.accountId && existing.accountId !== purchase.accountId) return { claimed: true };
      const revoked = Boolean(existing?.revoked);
      state.purchases.set(purchase.originalTransactionId, { ...existing, ...purchase, revoked });
      return { claimed: false, revoked };
    },
    async clearPurchaseRevocation(transactionId) {
      const existing = state.purchases.get(transactionId);
      if (existing) existing.revoked = false;
    },
    async claimGuestPurchases(accountId, emailHmacValue) {
      for (const purchase of state.purchases.values()) {
        if (!purchase.accountId && purchase.purchaserEmailHmac === emailHmacValue) purchase.accountId = accountId;
      }
    },
    async purchasesFor(accountId) {
      return [...state.purchases.values()].filter((item) => item.accountId === accountId && !item.revoked);
    },
    async hasLegacy(accountId) {
      return state.legacy.has(accountId);
    },
    async claimLegacy(accountId, transactionId, source) {
      const owner = state.legacyByTransaction.get(transactionId);
      if (state.legacyByTransaction.has(transactionId) && owner && owner !== accountId) return { claimed: true };
      state.legacy.set(accountId, { source, transactionId });
      state.legacyByTransaction.set(transactionId, accountId);
      return { claimed: false };
    },
    async hasEvent(eventId) {
      return state.events.has(eventId);
    },
    async addEvent(eventId) {
      state.events.add(eventId);
    },
    async claimEvent(eventId) {
      if (state.events.has(eventId)) return false;
      state.events.add(eventId);
      return true;
    },
    async enqueueRevokeRetry(tokenCiphertext) {
      const id = randomUUID();
      state.revokeRetries.set(id, { id, tokenCiphertext, attempts: 0 });
    },
    async dueRevokeRetries() {
      return [...state.revokeRetries.values()];
    },
    async finishRevokeRetry(id, ok) {
      if (ok) state.revokeRetries.delete(id);
      else {
        const row = state.revokeRetries.get(id);
        if (row) row.attempts += 1;
      }
    },
    async inspect() {
      return {
        accounts: state.accounts,
        emailIndex: state.emailIndex,
        magic: state.magic,
        purchases: state.purchases,
        events: state.events,
        legacy: state.legacy,
        rawAccounts: [...state.accounts.values()]
      };
    }
  };
  return repo;
}
