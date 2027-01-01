# Entitlement signing keys

Production Ed25519 keys are generated offline by the owner. They are not created by this repository, CI, or a deploy.

- Private key: Sensitive, Production-only environment variable `GLIDECUT_ED25519_PRIVATE_KEY`
- Public keys: embedded in the Mac apps as `gc-2027-a` and `gc-2027-b`
- The placeholder public keys currently in the app are not production keys
- Rotate by shipping the next public key before the server starts signing with the matching private key

Never commit a private key, `.p8` file, or production `.env`.
