/**
 * Pluggable rate-limit store. Production uses Postgres with one atomic upsert.
 * Tests may use the memory store. Runtime code never creates tables.
 */
export function createMemoryRateStore() {
  const buckets = new Map();
  let chain = Promise.resolve();
  return {
    async hit(key, limit, windowMs) {
      const run = chain.then(() => {
        const now = Date.now();
        const current = buckets.get(key);
        if (!current || now - current.started > windowMs) {
          buckets.set(key, { hits: 1, started: now });
          return true;
        }
        if (current.hits >= limit) return false;
        current.hits += 1;
        return true;
      });
      chain = run.then(() => undefined, () => undefined);
      return run;
    }
  };
}

export async function createPostgresRateStore(databaseUrl) {
  const { default: pg } = await import("pg");
  const pool = new pg.Pool({ connectionString: databaseUrl });
  return {
    async hit(key, limit, windowMs) {
      const result = await pool.query(
        `INSERT INTO rate_limits (key, hits, window_started_at)
         VALUES ($1, 1, now())
         ON CONFLICT (key) DO UPDATE SET
           hits = CASE
             WHEN rate_limits.window_started_at <= now() - ($2::bigint * interval '1 millisecond') THEN 1
             ELSE rate_limits.hits + 1
           END,
           window_started_at = CASE
             WHEN rate_limits.window_started_at <= now() - ($2::bigint * interval '1 millisecond') THEN now()
             ELSE rate_limits.window_started_at
           END
         RETURNING hits`,
        [key, windowMs]
      );
      return result.rows[0].hits <= limit;
    },
    async close() {
      await pool.end();
    }
  };
}

export function clientIP(req) {
  const forwarded = String(req.headers["x-forwarded-for"] ?? "").split(",")[0].trim();
  if (forwarded) return forwarded;
  return req.socket?.remoteAddress ?? "local";
}
