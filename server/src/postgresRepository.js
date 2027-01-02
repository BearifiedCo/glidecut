import { randomUUID } from "node:crypto";
import { hashToken, randomToken } from "./crypto.js";
import { decryptSecret, emailHmac, encryptSecret } from "./secrets.js";

const ACCESS_TTL_MS = 15 * 60 * 1000;
const REFRESH_TTL_MS = 30 * 24 * 60 * 60 * 1000;

export async function assertDmlOnlyRole(databaseUrl) {
  const { default: pg } = await import("pg");
  const client = new pg.Client({ connectionString: databaseUrl });
  await client.connect();
  try {
    const result = await client.query(`
      SELECT r.rolsuper, r.rolcreatedb, r.rolcreaterole,
             has_schema_privilege(current_user, 'public', 'CREATE') AS can_create,
             has_database_privilege(current_user, current_database(), 'CREATE') AS can_create_db,
             EXISTS (
               SELECT 1 FROM pg_tables
               WHERE schemaname = 'public'
                 AND (tableowner = current_user OR pg_has_role(current_user, tableowner, 'MEMBER'))
             ) AS owns_tables
      FROM pg_roles r
      WHERE r.rolname = current_user
    `);
    const row = result.rows[0];
    if (!row || row.rolsuper || row.rolcreatedb || row.rolcreaterole || row.can_create || row.can_create_db || row.owns_tables) {
      throw new Error("DATABASE_URL must use the DML-only glidecut_entitlements role");
    }
  } finally {
    await client.end();
  }
}

export async function createPostgresRepository(databaseUrl, dataKey, emailKey = dataKey) {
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
        const result = await q("SELECT * FROM accounts WHERE email_hmac = $1", [emailHmac(email, emailKey)]);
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
          [id, email ? emailHmac(email, emailKey) : null, email ? encryptSecret(email, dataKey) : null, appleSub]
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
        await q("DELETE FROM refresh_inflight WHERE started_at <= now() - interval '30 seconds'");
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
          await q("DELETE FROM sessions WHERE family_id = $1", [used.rows[0].family_id]);
          return { reused: true };
        }
        if (row.revoked || new Date(row.refresh_expires_at).getTime() < Date.now()) return null;
        await q("DELETE FROM sessions WHERE id = $1", [row.id]);
        await q("INSERT INTO used_refresh_tokens (refresh_hash, family_id) VALUES ($1, $2)", [hash, row.family_id]);
        return repo.issueSession(row.account_id, row.family_id);
      },
      async revokeRefresh(refreshToken) {
        const hash = hashToken(refreshToken);
        const current = await q("SELECT family_id FROM sessions WHERE refresh_hash = $1", [hash]);
        const used = current.rows[0] ? null : await q("SELECT family_id FROM used_refresh_tokens WHERE refresh_hash = $1", [hash]);
        const familyId = current.rows[0]?.family_id ?? used?.rows[0]?.family_id;
        if (!familyId) return false;
        await q("DELETE FROM sessions WHERE family_id = $1", [familyId]);
        return true;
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
             account_id = COALESCE(EXCLUDED.account_id, purchases.account_id),
             revoked = purchases.revoked OR EXCLUDED.revoked,
             purchaser_email_hmac = COALESCE(EXCLUDED.purchaser_email_hmac, purchases.purchaser_email_hmac)`,
          [randomUUID(), purchase.accountId, purchase.source, purchase.originalTransactionId, purchase.productId, purchase.environment, purchase.purchaserEmailHmac ?? null, Boolean(purchase.revoked)]
        );
      },
      async attachPurchase(purchase) {
        const result = await q(
          `INSERT INTO purchases (id, account_id, source, original_transaction_id, product_id, environment, purchaser_email_hmac, revoked)
           VALUES ($1, $2, $3, $4, $5, $6, $7, false)
           ON CONFLICT (original_transaction_id) DO UPDATE SET
             account_id = EXCLUDED.account_id,
             revoked = purchases.revoked OR EXCLUDED.revoked,
             purchaser_email_hmac = COALESCE(EXCLUDED.purchaser_email_hmac, purchases.purchaser_email_hmac)
           WHERE purchases.account_id IS NULL OR purchases.account_id = EXCLUDED.account_id
           RETURNING original_transaction_id, revoked`,
          [randomUUID(), purchase.accountId, purchase.source, purchase.originalTransactionId, purchase.productId, purchase.environment, purchase.purchaserEmailHmac ?? null]
        );
        if (!result.rows[0]) return { claimed: true };
        return { claimed: false, revoked: result.rows[0].revoked };
      },
      async clearPurchaseRevocation(transactionId) {
        await q("UPDATE purchases SET revoked = false WHERE original_transaction_id = $1", [transactionId]);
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
        const result = await q(
          `INSERT INTO legacy_grants (app_transaction_id, account_id, source)
           VALUES ($1, $2, $3)
           ON CONFLICT (app_transaction_id) DO UPDATE SET
             account_id = EXCLUDED.account_id,
             source = EXCLUDED.source
           WHERE legacy_grants.account_id IS NULL OR legacy_grants.account_id = EXCLUDED.account_id
           RETURNING app_transaction_id`,
          [transactionId, accountId, source]
        );
        if (!result.rows[0]) return { claimed: true };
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
      async claimEvent(eventId, source) {
        const result = await q(
          `INSERT INTO webhook_events (event_id, source) VALUES ($1, $2)
           ON CONFLICT (event_id) DO NOTHING
           RETURNING event_id`,
          [eventId, source]
        );
        return result.rowCount > 0;
      },
      async enqueueRevokeRetry(tokenCiphertext) {
        await q("INSERT INTO siwa_revoke_retries (id, token_ciphertext) VALUES ($1, $2)", [randomUUID(), tokenCiphertext]);
      },
      async dueRevokeRetries() {
        const result = await q(
          `UPDATE siwa_revoke_retries
           SET next_attempt_at = now() + interval '5 minutes'
           WHERE id IN (
             SELECT id FROM siwa_revoke_retries
             WHERE next_attempt_at <= now()
             FOR UPDATE SKIP LOCKED
           )
           RETURNING id, token_ciphertext`
        );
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
