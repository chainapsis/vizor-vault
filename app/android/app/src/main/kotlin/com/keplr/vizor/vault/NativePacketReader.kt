package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Borrow a big-endian cursor over a variable-length native packet. Positions
 * remain absolute, including for a field at a nonzero offset. The packet
 * owner still validates its schema and erases the backing bytes on exit.
 */
internal fun ByteArray.packetReader(offset: Int = 0, length: Int = size - offset): ByteBuffer =
    ByteBuffer.wrap(this, offset, length).order(ByteOrder.BIG_ENDIAN)
