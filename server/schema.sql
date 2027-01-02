-- Least-privilege entitlement schema. Apply this migration separately.
-- The runtime database role must be DML-only: SELECT, INSERT, UPDATE, DELETE.
-- It must not own these tables and must not have CREATE on schema public.
-- No recordings, cursor data, device fingerprints or payment card details.

CREATE TABLE accounts (
  id UUID PRIMARY KEY,
  email_hmac TEXT UNIQUE,
  email_ciphertext TEXT,
  apple_sub TEXT UNIQUE,
  apple_refresh_ciphertext TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE sessions (
  id UUID PRIMARY KEY,
  family_id UUID NOT NULL,
  account_id UUID NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
  refresh_hash TEXT NOT NULL UNIQUE,
  access_hash TEXT NOT NULL UNIQUE,
  refresh_expires_at TIMESTAMPTZ NOT NULL,
  access_expires_at TIMESTAMPTZ NOT NULL,
  revoked BOOLEAN NOT NULL DEFAULT false,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE used_refresh_tokens (
  refresh_hash TEXT PRIMARY KEY,
  family_id UUID NOT NULL,
  used_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE refresh_inflight (
  refresh_hash TEXT PRIMARY KEY,
  started_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Magic links keep an encrypted destination only until consume or expiry.
-- The raw token is never stored. claim_guest is set only by the server.
CREATE TABLE magic_links (
  token_hash TEXT PRIMARY KEY,
  email_hmac TEXT NOT NULL,
  email_ciphertext TEXT NOT NULL,
  claim_guest BOOLEAN NOT NULL DEFAULT false,
  expires_at TIMESTAMPTZ NOT NULL,
  consumed_at TIMESTAMPTZ
);

CREATE TABLE purchases (
  id UUID PRIMARY KEY,
  account_id UUID REFERENCES accounts(id) ON DELETE SET NULL,
  source TEXT NOT NULL,
  original_transaction_id TEXT NOT NULL UNIQUE,
  product_id TEXT NOT NULL,
  environment TEXT NOT NULL,
  purchaser_email_hmac TEXT,
  revoked BOOLEAN NOT NULL DEFAULT false,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE webhook_events (
  event_id TEXT PRIMARY KEY,
  source TEXT NOT NULL,
  received_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE legacy_grants (
  app_transaction_id TEXT PRIMARY KEY,
  account_id UUID REFERENCES accounts(id) ON DELETE SET NULL,
  source TEXT NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX legacy_grants_account_id ON legacy_grants (account_id) WHERE account_id IS NOT NULL;

CREATE TABLE rate_limits (
  key TEXT PRIMARY KEY,
  hits INTEGER NOT NULL,
  window_started_at TIMESTAMPTZ NOT NULL
);

CREATE TABLE siwa_revoke_retries (
  id UUID PRIMARY KEY,
  token_ciphertext TEXT NOT NULL,
  attempts INTEGER NOT NULL DEFAULT 0,
  next_attempt_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'glidecut_entitlements') THEN
    CREATE ROLE glidecut_entitlements LOGIN;
  END IF;
END
$$;

REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;
GRANT SELECT, INSERT, UPDATE, DELETE ON accounts, sessions, used_refresh_tokens, refresh_inflight, magic_links, purchases, webhook_events, legacy_grants, rate_limits, siwa_revoke_retries TO glidecut_entitlements;
