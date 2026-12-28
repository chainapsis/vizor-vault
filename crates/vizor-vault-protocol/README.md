# Vizor Vault Protocol

`vizor-vault-protocol` provides bounded Protobuf messages, binary QR frames,
Reed–Solomon recovery and binding hashes for Vizor Vault account exports,
signing requests and responses. Its Rust library name is `vizor_vault_protocol`.

See the bundled `PROTOCOL.md` for the wire format. Applications must validate
transactions and obtain approval independently of transport decoding.
