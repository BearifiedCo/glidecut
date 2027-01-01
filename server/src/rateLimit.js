import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname } from "node:path";

/**
 * Pluggable rate-limit store. Production uses the durable file or Postgres
 * implementation. Tests may use the memory store.
 */
export function createMemoryRateStore() {
  const buckets = new Map();
  return {
    async hit(key, limit, windowMs) {
      const now = Date.now();
      const recent = (buckets.get(key) ?? []).filter((stamp) => now - stamp < windowMs);
      if (recent.length >= limit) {
        buckets.set(key, recent);
        return false;
      }
      recent.push(now);
      buckets.set(key, recent);
      return true;
    }
  };
}

export function createFileRateStore(path) {
  let buckets = {};
  try { buckets = JSON.parse(readFileSync(path, "utf8")); } catch { buckets = {}; }
  const memory = createMemoryRateStore();
  return {
    async hit(key, limit, windowMs) {
      const allowed = await memory.hit(key, limit, windowMs);
      mkdirSync(dirname(path), { recursive: true });
      buckets[key] = { at: Date.now(), allowed };
      writeFileSync(path, JSON.stringify(buckets));
      return allowed;
    }
  };
}

export async function createPostgresRateStore(databaseUrl) {
  const { default: pg } = await import("pg");
  const pool = new pg.Pool({ connectionString: databaseUrl });
  await pool.query(`CREATE TABLE IF NOT EXISTS rate_limits (
    key TEXT PRIMARY KEY,
    hits INTEGER NOT NULL,
    window_started_at TIMESTAMPTZ NOT NULL
  )`);
  return {
    async hit(key, limit, windowMs) {
      const now = new Date();
      const current = await pool.query("SELECT hits, window_started_at FROM rate_limits WHERE key = $1", [key]);
      const row = current.rows[0];
      if (!row || now - new Date(row.window_started_at) > windowMs) {
        await pool.query(
          `INSERT INTO rate_limits (key, hits, window_started_at) VALUES ($1, 1, $2)
           ON CONFLICT (key) DO UPDATE SET hits = 1, window_started_at = EXCLUDED.window_started_at`,
          [key, now]
        );
        return true;
      }
      if (row.hits >= limit) return false;
      await pool.query("UPDATE rate_limits SET hits = hits + 1 WHERE key = $1", [key]);
      return true;
    }
  };
}

export function clientIP(req) {
  const forwarded = String(req.headers["x-forwarded-for"] ?? "").split(",")[0].trim();
  if (forwarded) return forwarded;
  return req.socket?.remoteAddress ?? "local";
}
