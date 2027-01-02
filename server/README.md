# GlideCut entitlement service

This folder holds the v0.3 account and entitlement service. It is meant to be deployed later as its own Vercel project with its own database and secrets.

This change does not create a Vercel project, Paddle account, App Store Connect in-app purchase, or any production secret, and it does not deploy anything.

## What it does

- Optional Sign in with Apple and email magic links
- Short-lived access tokens plus hashed, rotating refresh tokens with reuse detection
- Server-side sign-out
- Ed25519 entitlement tokens with `kid`, `aud` (the Mac bundle ID) and `iat`
- App Store Server Library verification, accepting sandbox as well as production
- Legacy grants only from a verified AppTransaction whose original version is 0.2.x
- Paddle webhook signature checks, idempotent fulfillment, and revocation only for approved refunds or chargebacks
- Apple refund notifications decode and verify `signedTransactionInfo`
- Sign in with Apple notifications verify Apple's JWKS, `iss`, `aud` and `exp`
- Account deletion with no personal-data tombstone
- Rate limits keyed by Vercel `x-forwarded-for` plus an account or email hash
- Request body size limit of 64 KiB
- Logs that omit email addresses and tokens

## Production startup

`src/server.js` calls `loadProductionConfig()` and exits if any required secret is missing. There is no fallback Paddle secret and no randomly generated signing key.

Required environment variables are listed in `.env.example`. Generate the Ed25519 signing key offline. Keep the private key only in the host secret store. The apps embed public keys only. See `docs/signing-keys.md`.

## Rate-limit store

The default limiter is in-memory and is only for tests and local runs. Production should provide a durable store, such as Upstash Redis or Vercel KV, that implements `hit(key, limit, windowMs)`.

## Persistence, email and recovery

Apply `schema.sql` separately before startup. Production `DATABASE_URL` must use the DML-only `glidecut_entitlements` role. Startup fails if that role is a superuser, can create databases or roles, has `CREATE` on schema `public`, or owns the entitlement tables. Runtime code never runs DDL. Failed Sign in with Apple revocations are retried by the Vercel Cron route `/v1/cron/siwa-revoke-retry`, which requires `Authorization: Bearer $CRON_SECRET`. `CRON_SECRET` must be a Sensitive, Production-only environment variable. Production opens Postgres from `DATABASE_URL` and uses the normalized tables as the only source of truth. Apple refresh tokens and account emails are encrypted with AES-256-GCM using `GLIDECUT_DATA_KEY`. Email lookup uses a separate `GLIDECUT_EMAIL_HMAC_KEY`. Startup fails if either key is missing or if the two keys are equal. Apple sign-in requires the authorization code so a refresh token is stored for later revocation. The original v0.2 buyer can reclaim a legacy grant with the same verified AppTransaction after the previous account is deleted. Guest-claim recovery trusts only the server-side magic-link flag. Sign in with Apple exchanges the authorization code on the server, stores the refresh token encrypted, and revokes it during authenticated account deletion. A failed revoke is logged and retried; it does not block deletion. There is no unauthenticated revoke route.

## Family Sharing

Family Sharing can restore the Mac App Store purchase on a family member's Mac. Cross-unlock through a different GlideCut account is rejected when `appAccountToken` does not match the signed-in account.

## Local tests

```sh
cd server
npm ci
npm test
```

`jsrsasign` remains a transitive dependency of `@apple/app-store-server-library`. This service does not import it directly. Replacing it is not feasible without replacing Apple's library.

Copy `.env.example` only when a later approved setup step creates real credentials.
