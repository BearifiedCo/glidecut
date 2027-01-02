const SENSITIVE = /email|token|authorization|password|secret|jws|receipt|refresh/i;

export function safeLog(event, fields = {}) {
  const cleaned = {};
  for (const [key, value] of Object.entries(fields)) {
    if (SENSITIVE.test(key)) continue;
    if (typeof value === "string" && value.includes("@")) continue;
    cleaned[key] = value;
  }
  console.log(JSON.stringify({ event, ...cleaned }));
}
