package com.chainapsis.seal

internal enum class CameraPurpose { REQUEST_REVIEW, RECEIVE_ADDRESS, SHARED_SPEND }

internal data class CameraAdmission(
    val token: Long,
    val viewId: Int,
    val handle: String,
    val generation: Long,
    val purpose: CameraPurpose,
)

internal class CameraAdmissionRegistry {
    private data class Entry(
        val admission: CameraAdmission,
        var close: (() -> Unit)? = null,
    )

    private val lock = Any()
    private var generation = 0L
    private var nextToken = 1L
    private var scanHandle: String? = null
    private var purpose = CameraPurpose.REQUEST_REVIEW
    private var entry: Entry? = null

    val hasOwner: Boolean get() = synchronized(lock) { scanHandle != null || entry != null }

    fun beginScan(handle: String, purpose: CameraPurpose): Boolean =
        synchronized(lock) {
            if (!CameraFramePolicy.isValidHandle(handle) || scanHandle != null || entry != null) {
                return@synchronized false
            }
            scanHandle = handle
            this.purpose = purpose
            true
        }

    fun reserve(viewId: Int, handle: String): CameraAdmission? =
        synchronized(lock) {
            if (scanHandle != handle || entry != null || !CameraFramePolicy.isValidHandle(handle)) {
                return@synchronized null
            }
            val admission = CameraAdmission(nextToken++, viewId, handle, generation, purpose)
            entry = Entry(admission)
            admission
        }

    fun attach(admission: CameraAdmission, close: () -> Unit): Boolean =
        synchronized(lock) {
            val current = entry ?: return@synchronized false
            if (current.admission != admission || admission.generation != generation) {
                return@synchronized false
            }
            current.close = close
            true
        }

    fun isActive(admission: CameraAdmission): Boolean =
        synchronized(lock) {
            admission.generation == generation && entry?.admission == admission
        }

    fun complete(admission: CameraAdmission): Boolean =
        synchronized(lock) {
            if (entry?.admission != admission || admission.generation != generation) {
                return@synchronized false
            }
            entry = null
            scanHandle = null
            true
        }

    fun release(admission: CameraAdmission): Boolean =
        synchronized(lock) {
            if (entry?.admission != admission || admission.generation != generation) {
                return@synchronized false
            }
            entry = null
            true
        }

    fun clearHandle(handle: String): (() -> Unit)? =
        synchronized(lock) {
            if (scanHandle != handle) return@synchronized null
            scanHandle = null
            val current = entry
            entry = null
            current?.close
        }

    fun invalidate(): (() -> Unit)? =
        synchronized(lock) {
            generation++
            scanHandle = null
            val current = entry
            entry = null
            current?.close
        }
}
