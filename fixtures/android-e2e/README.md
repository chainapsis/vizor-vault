# Android QR decoder fixtures

Each matrix text file starts with the exact expected QR text, followed by the
matrix side in modules and the row-major module string. In the module string,
`0` is white and `1` is black.

- `native-response-matrix.txt` is the first display matrix of a public synthetic
  ordinary Testnet signing-round response. The host renderer uses the native
  primary cycle's 400-byte fragment size and QR error correction M.
- `pure-barcode-response-matrix.txt` is a valid synthetic response QR used to
  exercise direct matrix decoding with the pure-barcode option.

`ExpectedQrMatrixDecoderControls` checks both fixtures' matrix shape and UR
prefix on the host JVM and rejects malformed inputs. `QrDecoderInstrumentation`
checks exact text from both matrices with the pure-barcode option and rejects
the native response matrix after its payload modules are corrupted. It also
checks the [image-plane fixtures](qr-decoder/README.md) through the native
camera-frame decoder.

Run these commands from the repository root to regenerate the native response
matrix.

```sh
cargo run --locked -p vault-test-host -- native-producer-response-qr-fixture \
  ordinary fixtures/native-producer-roundtrip/testnet-ordinary/response.cbor \
  artifacts/native-response-matrix
python3 - <<'PY'
import json
from pathlib import Path

output = Path("artifacts/native-response-matrix")
frames = json.loads((output / "frames.json").read_text())["frames"]
matrices = json.loads((output / "expected-matrices.json").read_text())["frames"]
frame, matrix = frames[0], matrices[0]
assert frame.startswith("ur:vv-round-response/")
assert matrix["index"] == 0 and matrix["count"] == len(frames) == len(matrices)
fixture = Path("fixtures/android-e2e/native-response-matrix.txt")
fixture.write_text("\n".join((frame, str(matrix["size"]), matrix["modules"])) + "\n")
PY
```
