# Development signing key

`fluence-DEVELOPMENT-ONLY.private` is a throwaway Ed25519 key used to sign the sample registry and the local test
registries. Its public half is in `App/Resources/TrustedKeys.dev.json`, which **only Debug builds load**.

It is deliberately not secret. Do not copy it anywhere that needs real trust, and do not add its public key to
`App/Resources/TrustedKeys.json` (the list release builds use). For a real publisher key see
"Production signing key" in `docs/extensions.md`.
