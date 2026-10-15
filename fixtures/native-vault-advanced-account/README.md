# Advanced native-vault account export

Public synthetic fixture only. This account holds no real funds.

The independent host command `advanced-account-qr-fixture` derives this canonical
CBOR from the frozen `fixtures/native-vault/account-export.cbor`. Its fixed
capability bits are7: Orchard receive verification1, Ironwood signing2 and
`mixed_pool_v1` signing4. Network, account index, seed fingerprint, UFVK and
account commitment must equal the frozen account. Capability bits are routing
metadata and grant no signing authority.

The baseline capability3 fixture remains unchanged. Native protected export
tests compare the actual exported bytes to this separate golden fixture.
Generic protocol and original request tests retain their baseline vectors.

Regenerate in an empty output directory:

```bash
cargo run --locked -p haze-test-host -- advanced-account-qr-fixture <output>
```

Copy the generated `account-export.cbor` to `account-export-advanced.cbor` only
after exact identity/canonical-encoding and cross-profile rejection tests pass.
The manifest records its byte count, hash, baseline hash and generator source.
This fixture does not establish native application, camera or physical custody
acceptance.
