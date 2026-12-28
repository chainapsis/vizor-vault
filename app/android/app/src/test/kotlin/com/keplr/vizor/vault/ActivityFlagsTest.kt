package com.keplr.vizor.vault

import java.nio.ByteBuffer
import org.junit.Assert.*
import org.junit.Test

class ActivityFlagsTest {
    @Test fun activityIsPrivateMetadataAndUnknownFlagsStillFailClosed() {
        fun snapshot(flags: Int) = SessionSnapshot.decode(ByteBuffer.allocate(40)
            .putInt(0).putInt(1).putLong(0).putLong(1).putLong(0).putInt(0).putInt(flags).array())
        val both = SnapshotFlag.RUST_OPERATION_ACTIVE or SnapshotFlag.PRIVATE_PRESENTATION
        assertEquals(both, snapshot(both)?.flags)
        assertEquals(snapshot(0)?.fields(), snapshot(both)?.fields())
        assertNull(snapshot(both or 16))
    }
}
