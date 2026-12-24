# Offline architecture

## What crosses the gap

| Direction | Data | What stays behind |
| --- | --- | --- |
| Vault → Wallet | Account name, viewing material, derivation information and optional post-quantum public key | Secret passphrase and spending keys |
| Wallet → Vault | A receiving address or a signing request | Online sync and broadcast state |
| Vault → Wallet | Approved response and signatures | Local credentials and spending keys |

For a Sapling spend that needs proving material, Vault releases the required proof-generation keys only inside that approved response. Treat every response as private. An address check returns its verdict only on Vault.

## Offline app and offline phone

Vault uses QR as its only product data channel. It does not sync, create transaction proofs, broadcast, upload analytics or send remote crash reports. It has no wallet transport over Bluetooth, NFC, USB, clipboard or deep links. Wallet handles the network and finalizes payments.

The operating system and other apps have their own network access. Airplane Mode and Vault’s connection warning cannot establish isolation. Follow the [preparation checklist](../guide/prepare.md) and recheck radios after system changes.
