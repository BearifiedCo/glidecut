import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname } from "node:path";

function revive(store) {
  for (const key of ["accounts", "emailIndex", "appleIndex", "sessions", "access", "usedRefresh", "magic", "purchases", "legacy", "legacyByTransaction"]) {
    if (!(store[key] instanceof Map)) store[key] = new Map(Object.entries(store[key] ?? {}));
  }
  if (!(store.events instanceof Set)) store.events = new Set(store.events ?? []);
  return store;
}

function dump(store) {
  return JSON.stringify({
    accounts: Object.fromEntries(store.accounts),
    emailIndex: Object.fromEntries(store.emailIndex),
    appleIndex: Object.fromEntries(store.appleIndex),
    sessions: Object.fromEntries(store.sessions),
    access: Object.fromEntries(store.access),
    usedRefresh: Object.fromEntries(store.usedRefresh),
    magic: Object.fromEntries(store.magic),
    purchases: Object.fromEntries(store.purchases),
    legacy: Object.fromEntries(store.legacy),
    legacyByTransaction: Object.fromEntries(store.legacyByTransaction ?? []),
    events: [...store.events]
  });
}

export function createFileStore(path, seed) {
  let store = seed;
  try {
    store = revive(JSON.parse(readFileSync(path, "utf8")));
  } catch {
    store = seed;
  }
  store.persist = async () => {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, dump(store));
  };
  return store;
}

export async function createPostgresStore(databaseUrl, seed) {
  const { default: pg } = await import("pg");
  const pool = new pg.Pool({ connectionString: databaseUrl });
  await pool.query(`CREATE TABLE IF NOT EXISTS service_snapshots (
    id TEXT PRIMARY KEY,
    payload JSONB NOT NULL,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
  )`);
  const existing = await pool.query("SELECT payload FROM service_snapshots WHERE id = $1", ["main"]);
  const store = existing.rows[0] ? revive(existing.rows[0].payload) : seed;
  store.persist = async () => {
    await pool.query(
      `INSERT INTO service_snapshots (id, payload, updated_at) VALUES ($1, $2::jsonb, now())
       ON CONFLICT (id) DO UPDATE SET payload = EXCLUDED.payload, updated_at = now()`,
      ["main", dump(store)]
    );
  };
  store.close = () => pool.end();
  return store;
}

export async function persistStore(store) {
  if (typeof store.persist === "function") await store.persist();
}
