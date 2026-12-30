# Vault Icons

[icons.json](icons.json) lists the monochrome SVGs used by Flutter. From the repository root, install the [conversion dependencies](requirements.txt) in your Python environment. Run `python3 -I -B scripts/generate-vault-icons.py --check` to compare the inventory, callers and generated Dart paths. Run `python3 -I -B scripts/generate-vault-icons.py` to regenerate `app/lib/core/design/widgets/vault_icon_paths.g.dart`.
