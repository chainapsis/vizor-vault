# Native-vault-matching producer capture

This immutable public synthetic capture comes from the private Companion
commit `16dabe97bcc34e258eb73ce39f6c38efc631463e`. Root independently checked
the committed source blobs and every indexed artifact before copying them.
The original INDEX and sixteen exported files are unchanged; this README is
additional documentation, outside the original inventory.

The account uses BIP39 zero256 entropy, 24 words, an empty passphrase and the
64-byte derived seed, Account 0 on Testnet. It matches native Vault recovery
material. It is distinct from the raw zero32 seed used by the older SDK and
approved-schedule captures. No real funds or user secrets are present.

| Profile | Captured request | Independently checked producer facts |
| --- | --- | --- |
| `maximum-no-change` | Native shared kind 2 | Three Ironwood inputs totaling 120,000 zat; recipient 105,000; ZIP-317 fee 15,000; no change |
| `v5-external-sapling` | Test-exporter kind 10 | Foreign Sapling recipient 10,000; normal owned Orchard change 70,000; fee 20,000; external debit 30,000 |
| `v5-owned-internal-sapling` | Test-exporter kind 10 | Genuine internal Sapling self-recipient 10,000; normal owned Orchard change 70,000; external payment 0; fee and external debit 20,000 |

The third profile does not claim that default Orchard funding chooses Sapling
change. The existing producer remains unchanged. Its complete ordered public
synthetic signature set was checked against the retained original PCZT;
missing, extra and corrupt signatures were rejected in the producer harness.

`compact.pczt` and `request.cbor` are the exact proposed signer input.
`original.pczt` is the retained full producer input. Review fields in the
manifest are diagnostic expectations, never signing authority.

The INDEX SHA-256 is
`8909e290ceb07ab239a9e262505445c7c5f1fc5a2a7e77445aa43dba75554fa6`.
Its original inventory contains 16 files totaling 56,185 bytes. The canonical
validation source is `8e95acbdaf835e11a5b83bd5572972f2f2769be1`.

This capture contains no proven PCZT. Protected Vault signing, native
kind-10/11 Companion handling, proof generation and cryptographic proof
verification, final transaction extraction, paired-device exchange and chain
acceptance require separate evidence. Importing these files establishes only
their committed source, exact bytes and captured producer facts.
