import { randomUUID } from "node:crypto";
import { hashToken, randomToken } from "./crypto.js";
import { decryptSecret, emailHmac, encryptSecret } from "./secrets.js";

const ACCESS_TTL_MS = 15 * 60 * 1000;
const REFRESH_TTL_MS = 30 * 24 * 60 * 60 * 1000;

export async function createPostgresRepository(databaseUrl, dataKey) {
  const { default: pg } = await import("pg");
  const pool = new pg.Pool({ connectionString: databaseUrl });

  function accountView(row) {
    if (!row) return null;
    return {
      id: row.id,
      email: row.email_ciphertext ? decryptSecret(row.email_ciphertext, dataKey) : null,
      appleSub: row.apple_sub,
      appleRefreshToken: row.apple_refresh_ciphertext ? decryptSecret(row.apple_refresh_ciphertext, dataKey) : null
    };
  }

  function bind(client) {
    const q = (text, params) => client.query(text, params);
    const repo = {
      kind: "postgres",
      async withTransaction(fn) {
        if (client !== pool) return fn(repo);
        const tx = await pool.connect();
        try {
          await tx.query("BEGIN");
          const result = await fn(bind(tx));
          await tx.query("COMMIT");
          return result;
        } catch (error) {
          await tx.query("ROLLBACK");
          throw error;
        } finally {
          tx.release();
        }
      },
      async findAccountById(id) {
        const result = await q("SELECT * FROM accounts WHERE id = $1", [id]);
        return accountView(result.rows[0]);
      },
      async findAccountByEmail(email) {
        const result = await q("SELECT * FROM accounts WHERE email_hmac = $1", [emailHmac(email, dataKey)]);
        return accountView(result.rows[0]);
      },
      async findAccountByAppleSub(sub) {
        const result = await q("SELECT * FROM accounts WHERE apple_sub = $1", [sub]);
        return accountView(result.rows[0]);
      },
      async createAccount({ email = null, appleSub = null }) {
        const id = randomUUID();
        await q(
          `INSERT INTO accounts (id, email_hmac, email_ciphertext, apple_sub)
           VALUES ($1, $2, $3, $4)`,
          [id, email ? emailHmac(email, dataKey) : null, email ? encryptSecret(email, dataKey) : null, appleSub]
        );
        return repo.findAccountById(id);
      },
      async setAppleRefreshToken(accountId, token) {
        await q("UPDATE accounts SET apple_refresh_ciphertext = $2 WHERE id = $1", [
          accountId,
          token ? encryptSecret(token, dataKey) : null
        ]);
      },
      async deleteAccount(accountId) {
        await q("DELETE FROM accounts WHERE id = $1", [accountId]);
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
          refreshExpiresAt: new Date(Date.now() + REFRESH_TTL_MS),
          accessExpiresAt: new Date(Date.now() + ACCESS_TTL_MS)
        };
        await q(
          `INSERT INTO sessions (id, family_id, account_id, refresh_hash, access_hash, refresh_expires_at, access_expires_at)
           VALUES ($1, $2, $3, $4, $5, $6, $7)`,
          [session.id, session.familyId, session.accountId, session.refreshHash, session.accessHash, session.refreshExpiresAt, session.accessExpiresAt]
        );
        return { refreshToken, accessToken, session };
      },
      async accountFromAccess(accessToken) {
        const result = await q(
          `SELECT a.* FROM sessions s JOIN accounts a ON a.id = s.account_id
           WHERE s.access_hash = $1 AND s.revoked = false AND s.access_expires_at > now()`,
          [hashToken(accessToken)]
        );
        return accountView(result.rows[0]);
      },
      async rotateRefresh(refreshToken) {
        const hash = hashToken(refreshToken);
        const claimed = await q(
          `INSERT INTO refresh_inflight (refresh_hash) VALUES ($1)
           ON CONFLICT (refresh_hash) DO NOTHING
           RETURNING refresh_hash`,
          [hash]
        );
        if (!claimed.rows[0]) {
          for (let i = 0; i < 40; i += 1) {
            const pending = await q("SELECT 1 FROM refresh_inflight WHERE refresh_hash = $1", [hash]);
            if (!pending.rows[0]) break;
            await new Promise((resolve) => setTimeout(resolve, 25));
          }
          return { retry: true };
        }
        try {
          return await repo.rotateClaimed(hash);
        } finally {
          await q("DELETE FROM refresh_inflight WHERE refresh_hash = $1", [hash]);
        }
      },
      async rotateClaimed(hash) {
        const current = await q("SELECT * FROM sessions WHERE refresh_hash = $1 FOR UPDATE", [hash]);
        const row = current.rows[0];
        if (!row) {
          const used = await q("SELECT family_id, used_at FROM used_refresh_tokens WHERE refresh_hash = $1", [hash]);
          if (!used.rows[0]) return null;
          if (Date.now() - new Date(used.rows[0].used_at).getTime() < 1500) return { retry: true };
          await q("DELETE FROM sessions WHERE family_id = $1", [used.rows[0].family_id]);
          return { reused: true };
        }
        if (row.revoked || new Date(row.refresh_expires_at).getTime() < Date.now()) return null;
        await q("DELETE FROM sessions WHERE id = $1", [row.id]);
        await q("INSERT INTO used_refresh_tokens (refresh_hash, family_id) VALUES ($1, $2)", [hash, row.family_id]);
        return repo.issueSession(row.account_id, row.family_id);
      },
      async revokeAccess(accessToken) {
        const result = await q("SELECT family_id FROM sessions WHERE access_hash = $1", [hashToken(accessToken)]);
        if (!result.rows[0]) return false;
        await q("DELETE FROM sessions WHERE family_id = $1", [result.rows[0].family_id]);
        return true;
      },
      async putMagicLink(tokenHash, record) {
        await q(
          `INSERT INTO magic_links (token_hash, email_hmac, email_ciphertext, claim_guest, expires_at)
           VALUES ($1, $2, $3, $4, $5)`,
          [tokenHash, record.emailHmac, record.emailCiphertext, Boolean(record.claimGuest), new Date(record.expiresAt)]
        );
      },
      async takeMagicLink(tokenHash) {
        const result = await q(
          `DELETE FROM magic_links WHERE token_hash = $1 AND expires_at > now() AND consumed_at IS NULL
           RETURNING email_hmac, email_ciphertext, claim_guest, expires_at`,
          [tokenHash]
        );
        const row = result.rows[0];
        if (!row) return null;
        return {
          emailHmac: row.email_hmac,
          emailCiphertext: row.email_ciphertext,
          claimGuest: row.claim_guest,
          expiresAt: new Date(row.expires_at).getTime()
        };
      },
      async getPurchase(transactionId) {
        const result = await q("SELECT * FROM purchases WHERE original_transaction_id = $1", [transactionId]);
        const row = result.rows[0];
        if (!row) return null;
        return {
          accountId: row.account_id,
          source: row.source,
          originalTransactionId: row.original_transaction_id,
          productId: row.product_id,
          environment: row.environment,
          purchaserEmailHmac: row.purchaser_email_hmac,
          revoked: row.revoked
        };
      },
      async savePurchase(purchase) {
        await q(
          `INSERT INTO purchases (id, account_id, source, original_transaction_id, product_id, environment, purchaser_email_hmac, revoked)
           VALUES ($1, $2, $3, $4, $5, $6, $7, $8)
           ON CONFLICT (original_transaction_id) DO UPDATE SET
             account_id = EXCLUDED.account_id,
             revoked = EXCLUDED.revoked,
             purchaser_email_hmac = COALESCE(EXCLUDED.purchaser_email_hmac, purchases.purchaser_email_hmac)`,
          [randomUUID(), purchase.accountId, purchase.source, purchase.originalTransactionId, purchase.productId, purchase.environment, purchase.purchaserEmailHmac ?? null, Boolean(purchase.revoked)]
        );
      },
      async claimGuestPurchases(accountId, emailHmacValue) {
        await q(
          "UPDATE purchases SET account_id = $1 WHERE account_id IS NULL AND purchaser_email_hmac = $2",
          [accountId, emailHmacValue]
        );
      },
      async purchasesFor(accountId) {
        const result = await q("SELECT * FROM purchases WHERE account_id = $1 AND revoked = false", [accountId]);
        return result.rows;
      },
      async hasLegacy(accountId) {
        const result = await q("SELECT 1 FROM legacy_grants WHERE account_id = $1", [accountId]);
        return result.rowCount > 0;
      },
      async claimLegacy(accountId, transactionId, source) {
        const existing = await q("SELECT account_id FROM legacy_grants WHERE app_transaction_id = $1", [transactionId]);
        if (existing.rows[0] && existing.rows[0].account_id !== accountId) return { claimed: true };
        try {
          await q(
            `INSERT INTO legacy_grants (account_id, source, app_transaction_id)
             VALUES ($1, $2, $3)
             ON CONFLICT (account_id) DO UPDATE SET source = EXCLUDED.source, app_transaction_id = EXCLUDED.app_transaction_id`,
            [accountId, source, transactionId]
          );
        } catch (error) {
          if (error.code === "23505") return { claimed: true };
          throw error;
        }
        return { claimed: false };
      },
      async hasEvent(eventId) {
        const result = await q("SELECT 1 FROM webhook_events WHERE event_id = $1", [eventId]);
        return result.rowCount > 0;
      },
      async addEvent(eventId, source) {
        await q(
          "INSERT INTO webhook_events (event_id, source) VALUES ($1, $2) ON CONFLICT (event_id) DO NOTHING",
          [eventId, source]
        );
      },
      async enqueueRevokeRetry(tokenCiphertext) {
        await q("INSERT INTO siwa_revoke_retries (id, token_ciphertext) VALUES ($1, $2)", [randomUUID(), tokenCiphertext]);
      },
      async dueRevokeRetries() {
        const result = await q("SELECT id, token_ciphertext FROM siwa_revoke_retries WHERE next_attempt_at <= now()");
        return result.rows.map((row) => ({ id: row.id, tokenCiphertext: row.token_ciphertext }));
      },
      async finishRevokeRetry(id, ok) {
        if (ok) await q("DELETE FROM siwa_revoke_retries WHERE id = $1", [id]);
        else await q("UPDATE siwa_revoke_retries SET attempts = attempts + 1, next_attempt_at = now() + interval '5 minutes' WHERE id = $1", [id]);
      },
      async close() {
        await pool.end();
      }
    };
    return repo;
  }

  return bind(pool);
}
