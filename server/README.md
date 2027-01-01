# GlideCut entitlement service

This folder holds the v0.3 account and entitlement service. It is meant to be deployed later as its own Vercel project with its own database and secrets.

This change does not create a Vercel project, Paddle account, App Store Connect in-app purchase, or any production secret, and it does not deploy anything.

## What it does

- Optional Sign in with Apple and email magic links
- Hashed, rotating refresh tokens
- Ed25519 entitlement tokens with `kid`, `aud` and `iat`
- App Store Server Library verification, accepting sandbox as well as production
- Paddle webhook signature checks, idempotent fulfillment and refund revocation
- Account deletion with no personal-data tombstone
- Rate limits and logs that omit email addresses and tokens

## Local tests

```sh
cd server
npm install
npm test
```

Copy `.env.example` only when a later approved setup step creates real credentials.
