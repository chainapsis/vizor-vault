# Android QR decoder fixtures

Each `.y.z` file contains a zlib-compressed 8-bit luminance plane in row-major
order. The row stride is the image width and the pixel stride is one byte.
The adjacent `.y.z.txt` file contains the complete expected UTF-8 payload.

The three `portrait-720x1280-ur200-*` fixtures encode a public synthetic UR
part with 200 bytes of fragment data and use zero rotation. The
`ordinary-landscape-640x480-rotation90` fixture encodes plain text with
90-degree image rotation metadata.

`QrDecoderInstrumentation` verifies the inflated plane length, supplies
the plane and rotation as an `ImageProxy` to the production
`QrFrameDecoder`, and requires the zxing-cpp JNI result to match the
expected text exactly.
