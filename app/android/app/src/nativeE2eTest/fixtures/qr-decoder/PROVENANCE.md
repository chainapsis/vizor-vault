# Public synthetic decoder fixtures

The three `t002-fail*` files are the public synthetic 720 x 1280 Y-plane
captures described by the external `qrbench-android-frames-2026-10-23` report.
They were captured from a synthetic 200-byte UR part and contain no wallet
data. Each adjacent text file freezes its complete expected payload.

`ordinary-landscape-640x480-rotation90.y.z` is a deterministic public 640 x
480 Y plane generated once with ZXing Java 3.5.4's `QRCodeWriter`. It centers a
256 x 256 QR with a four-module quiet zone on white and encodes the adjacent
plain-text value. The instrumentation supplies rotation metadata of 90 degrees
to exercise the zxing-cpp `ImageProxy` metadata path. Runtime tests do not
generate a QR and do not depend on Java ZXing.

Every `.y.z` file is zlib-compressed raw 8-bit luminance. The focused Android
instrumentation inflates these files, calls the production
`QrFrameDecoder.decode(ImageProxy)` boundary, and requires exact zxing-cpp JNI
output. These fixtures establish deterministic decoder regression coverage,
not live-camera throughput or thermal performance.
