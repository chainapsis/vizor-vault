# Android QR decoder fixtures

Each matrix text file starts with the exact expected QR text, followed by the
matrix side in modules and the row-major module string. In the module string,
`0` is white and `1` is black.

Both matrices come from one public synthetic Testnet signing-round response
for the maximum-no-change case. The host renderer uses the native primary
cycle's 400-byte fragment size and QR error correction M.

- `native-response-matrix.txt` holds frame 1 of 2 and supplies the corruption
  control.
- `pure-barcode-response-matrix.txt` holds frame 2 of 2 for exact decoding with
  the pure-barcode option.

`ExpectedQrMatrixDecoderControls` checks both fixtures' matrix shape and UR
prefix on the host JVM and rejects malformed inputs. `QrDecoderInstrumentation`
checks exact text from both matrices with the pure-barcode option and rejects
the native response matrix after its payload modules are corrupted. It also
checks the [image-plane fixtures](qr-decoder/README.md) through the native
camera-frame decoder.

Run these commands from the repository root to regenerate both matrices.

```sh
cargo run --locked -p vault-test-host -- native-producer-response-qr-fixture \
  maximum-no-change \
  fixtures/native-producer-roundtrip/testnet-maximum-no-change/response.cbor \
  artifacts/native-response-matrices
python3 - <<'PY'
import json
from pathlib import Path

output = Path("artifacts/native-response-matrices")
frames = json.loads((output / "frames.json").read_text())["frames"]
matrices = json.loads((output / "expected-matrices.json").read_text())["frames"]
names = ("native-response-matrix.txt", "pure-barcode-response-matrix.txt")
assert len(frames) == len(matrices) == len(names)
for index, (name, frame, matrix) in enumerate(zip(names, frames, matrices)):
    assert frame.startswith(f"ur:vv-round-response/{index + 1}-{len(names)}/")
    assert matrix["index"] == index and matrix["count"] == len(names)
    fixture = Path("fixtures/android-e2e") / name
    fixture.write_text("\n".join((frame, str(matrix["size"]), matrix["modules"])) + "\n")
PY
```
