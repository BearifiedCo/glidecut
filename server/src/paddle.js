import { createHmac } from "node:crypto";
import { safeEqual } from "./crypto.js";

export function verifyPaddleSignature(rawBody, header, secret, { now = Date.now(), toleranceMs = 5 * 60 * 1000 } = {}) {
  if (!header || !secret) return false;
  const parts = Object.fromEntries(
    String(header).split(";").map((item) => {
      const [key, ...rest] = item.split("=");
      return [key.trim(), rest.join("=")];
    })
  );
  const ts = Number(parts.ts);
  const digest = parts.h1;
  if (!Number.isFinite(ts) || !digest) return false;
  if (Math.abs(now - ts * 1000) > toleranceMs) return false;
  const expected = createHmac("sha256", secret).update(`${parts.ts}:${rawBody}`).digest("hex");
  return safeEqual(expected, digest);
}

export function paddleEventId(payload) {
  return payload.event_id || payload.notification_id || payload.data?.id;
}
