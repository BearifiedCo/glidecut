/**
 * Pluggable rate-limit store. Production should swap the memory store for a
 * durable backend such as Upstash Redis or Vercel KV that implements:
 *   hit(key, limit, windowMs) -> Promise<boolean>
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

export function clientIP(req) {
  const forwarded = String(req.headers["x-forwarded-for"] ?? "").split(",")[0].trim();
  if (forwarded) return forwarded;
  return req.socket?.remoteAddress ?? "local";
}
