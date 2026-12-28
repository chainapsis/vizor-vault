package com.keplr.vizor.vault

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.nio.ByteBuffer
import java.security.Provider
import java.security.Security
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.annotation.Implementation
import org.robolectric.annotation.Implements
import org.robolectric.shadow.api.Shadow
import org.robolectric.util.ReflectionHelpers

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35], shadows = [StorageStartupNativeBridge::class])
class AndroidWalletStorageTest {
    @Test fun onlyTypedWriteErrorsPublishASingleStorageNotice() {
        StorageFullNotice.observeWriteFailure(java.io.IOException("ENOSPC"))
        StorageFullNotice.observeWriteFailure(android.system.ErrnoException("sync", android.system.OsConstants.EIO))
        assertFalse(StorageFullNotice.take())
        val full = android.system.ErrnoException("sync", android.system.OsConstants.ENOSPC)
        StorageFullNotice.observeWriteFailure(java.io.IOException(full))
        assertTrue(StorageFullNotice.take())
        assertFalse(StorageFullNotice.take())
    }

    private val mainThread = Thread.currentThread()
    private val keyStoreProvider = object : Provider("VaultWalletStorageStartupFixture", 1.0, "Public empty keystore fixture") {
        init { put("KeyStore.AndroidKeyStore", FaultingMetadataKeyStoreSpi::class.java.name) }
    }

    @Before fun reset() {
        FaultingMetadataKeyStoreSpi.unavailable = false
        FaultingMetadataKeyStoreSpi.present = false
        check(Security.insertProviderAt(keyStoreProvider, 1) == 1)
        StorageStartupNativeBridge.__staticInitializer__()
        AndroidWalletStorage.resetForTest()
        StorageStartupNativeBridge.reset()
        assertTrue(Shadow.extract<Any>(NativeBridge) is StorageStartupNativeBridge)
    }

    @After fun cleanup() {
        Security.removeProvider(keyStoreProvider.name)
        AndroidWalletStorage.resetForTest()
        StorageStartupNativeBridge.reset()
    }

    private fun observeInventory(): AndroidVaultInventory {
        val worker = Executors.newSingleThreadExecutor()
        val done = CountDownLatch(1)
        var value: Any? = null
        var observed: AndroidVaultInventory? = null
        var thrown: Throwable? = null
        var errorCode: String? = null
        try {
            val channel = VaultObservationChannel(
                admission = AndroidRustAdmission(),
                storage = AndroidVaultStorageGate(),
                worker = worker,
                ui = Executor { it.run() },
                refusal = { null },
                inventory = {
                    try {
                        MultiWalletInventory.read(RuntimeEnvironment.getApplication()).also { observed = it }
                    } catch (error: Throwable) {
                        thrown = error
                        AndroidVaultInventory(VaultInventoryState.UNAVAILABLE)
                    }
                },
                capacity = { false },
                capabilities = { emptyMap() },
                observePrivacy = {},
                inventoryReply = { it.wire() },
                acknowledge = { null },
            )
            channel.handle(MethodCall("vaultInventory", null), object : MethodChannel.Result {
                override fun success(result: Any?) { value = result; done.countDown() }
                override fun error(code: String, message: String?, details: Any?) {
                    errorCode = code
                    done.countDown()
                }
                override fun notImplemented() = fail("Inventory reply is required")
            })
            assertTrue(done.await(10, TimeUnit.SECONDS))
            if (thrown != null) throw AssertionError("inventory failure: " + thrown + "\n" + thrown.stackTraceToString(), thrown)
            assertNull(errorCode)
            return checkNotNull(observed)
        } finally {
            worker.shutdownNow()
        }
    }

    @Test fun startupObservationInstallsVaultAreaOnWorkerRetriesUnavailableAndOncePerProcess() {
        StorageStartupNativeBridge.installReplies.add(VaultStatusCode.UNAVAILABLE)
        assertEquals(VaultInventoryState.UNAVAILABLE, observeInventory().state)
        assertEquals(1, StorageStartupNativeBridge.installCalls)
        assertEquals(0, StorageStartupNativeBridge.walletCalls)
        assertTrue(StorageStartupNativeBridge.installThreads.all { it !== mainThread })
        assertEquals(StorageArea.VAULT, StorageStartupNativeBridge.area)
        assertTrue(StorageStartupNativeBridge.path!!.endsWith("vault-root-v1"))

        StorageStartupNativeBridge.installReplies.add(VaultStatusCode.OK)
        val empty = observeInventory()
        assertEquals(VaultInventoryState.EMPTY, empty.state)
        assertEquals(2, StorageStartupNativeBridge.installCalls)
        assertEquals(1, StorageStartupNativeBridge.walletCalls)
        assertEquals(34, StorageStartupNativeBridge.command)
        assertEquals(WalletRootFact.ABSENT.toByte(), StorageStartupNativeBridge.observeFact)
        assertTrue(StorageStartupNativeBridge.installThreads.all { it !== mainThread })

        // A second Activity (and every later read) reuses the process install.
        assertEquals(VaultInventoryState.EMPTY, observeInventory().state)
        assertEquals(VaultInventoryState.EMPTY, observeInventory().state)
        assertEquals(2, StorageStartupNativeBridge.installCalls)

        // Pending from an already-installed process counts as success too.
        AndroidWalletStorage.resetForTest()
        StorageStartupNativeBridge.reset()
        StorageStartupNativeBridge.installReplies.add(VaultStatusCode.PENDING)
        val context = RuntimeEnvironment.getApplication()
        assertTrue(AndroidWalletStorage.ensureInstalled(context))
        assertTrue(AndroidWalletStorage.ensureInstalled(context))
        assertEquals(1, StorageStartupNativeBridge.installCalls)
    }
}

@Implements(NativeBridge::class, isInAndroidSdk = false)
class StorageStartupNativeBridge {
    @Implementation fun storageInstall(area: Int, path: ByteArray): Int {
        installCalls++
        StorageStartupNativeBridge.area = area
        StorageStartupNativeBridge.path = path.toString(Charsets.UTF_8)
        installThreads.add(Thread.currentThread())
        return installReplies.removeFirstOrNull() ?: VaultStatusCode.OK
    }

    @Implementation fun walletCall(command: Int, input: ByteBuffer, length: Int): ByteArray {
        walletCalls++
        StorageStartupNativeBridge.command = command
        assertTrue(input.isDirect)
        val source = input.duplicate()
        val fields = List(8) {
            val size = source.int
            ByteArray(size).also(source::get)
        }
        assertFalse(source.hasRemaining())
        assertEquals(32 + fields.sumOf { it.size }, length)
        if (command == 34) {
            observeFact = fields[7].single()
            val extra = byteArrayOf(WalletOrphanCode.ABSENT.toByte(), 0)
            return ByteBuffer.allocate(60 + extra.size).putInt(0).putInt(0).putLong(0)
                .put(ByteArray(32)).putInt(0).putInt(0).putInt(extra.size).put(extra).array()
        }
        error("Unexpected wallet command $command")
    }

    companion object {
        var installCalls = 0
        var walletCalls = 0
        var command = -1
        var area = -1
        var path: String? = null
        var observeFact: Byte = -1
        val installReplies = ArrayDeque<Int>()
        val installThreads = mutableListOf<Thread>()
        fun reset() {
            installCalls = 0
            walletCalls = 0
            command = -1
            area = -1
            path = null
            observeFact = -1
            installReplies.clear()
            installThreads.clear()
        }
        @JvmStatic @Implementation fun __staticInitializer__() {
            val constructor = NativeBridge::class.java.getDeclaredConstructor().apply { isAccessible = true }
            ReflectionHelpers.setStaticField(NativeBridge::class.java, "INSTANCE", constructor.newInstance())
        }
    }
}
