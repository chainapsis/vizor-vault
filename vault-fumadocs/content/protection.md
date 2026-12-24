# Key and screen protection

## Local storage

Each vault is encrypted separately using a credential-derived key with Argon2id and a device binding through the OS keystore or Keychain. The native layer owns seeds and spending keys and clears secret buffers on exit. During setup the interface handles individual words temporarily. A device backup is no substitute for the written recovery words.

## Authorization and locking

Sensitive actions such as changing credentials, enabling Testnet or removing a vault require fresh authorization. Failed attempts share a persistent delay policy. Interactive authorization and protected reveal flows have a five-minute upper limit and can end earlier.

For an open passphrase account, external focus loss or backgrounding starts a grace period capped at 15 seconds or the configured auto-lock delay, whichever is shorter. A zero delay locks immediately. Locking discards the active passphrase account.

## Screen protection

Vault covers sensitive views during background transitions. Android requests secure window protection. On iOS, screenshot notification can arrive after capture. Vault revokes an active recovery display when it detects capture. Never rely on these measures to keep a photographed backup secret.

The local security log records event types and times. It excludes keys, addresses, amounts and QR payloads. Keep private information out of support messages too.
