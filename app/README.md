# Seal mobile prototype

Synthetic Android/iOS review app using the shared native G1 validator. No vault, recovery, authorization or signing operation is exposed. See [the mobile contract](../docs/G2_MOBILE.md) for architecture, commands, platform differences and remaining physical validation.

Run checks from the repository root with `bash scripts/verify-g2.sh host|android|ios`. Flutter is pinned through FVM; Android and iOS builds invoke the shared native build script. Physical-device installation and production signing are separate work.
