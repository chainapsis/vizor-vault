# Public Sapling payment vectors

These synthetic NU7 Testnet V6 vectors come from the accepted core-only
Sapling payment proof run at e1e686ff. Each directory copies the original
PCZT, canonical signer request and public response from the corresponding
proof-v6-nu7-testnet destination. The manifest records each byte count and
SHA-256. The request carries the signer PCZT. The original remains separate
for independent verification of new app responses.

The destinations cover external Ironwood, external P2PKH, wallet-owned P2PKH
and external P2SH. No live wallet data or spending key is used.
