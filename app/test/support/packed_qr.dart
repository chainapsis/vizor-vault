import 'dart:typed_data';

Uint8List packedQr(String bits) {
  final bytes = Uint8List((bits.length + 7) >> 3);
  for (var i = 0; i < bits.length; i++) {
    if (bits[i] == '1') bytes[i >> 3] |= 0x80 >> (i & 7);
  }
  return bytes;
}
