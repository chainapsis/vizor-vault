package com.keplr.vizor.vault

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executor

/** Passive observations only. The separate vaultInspect path owns viewing preparation. */
internal class VaultObservationChannel(
    private val admission: AndroidRustAdmission,
    private val storage: AndroidVaultStorageGate,
    private val worker: Executor,
    private val ui: Executor,
    private val refusal: () -> VaultFailureCode?,
    private val inventory: () -> AndroidVaultInventory,
    private val capacity: () -> Boolean,
    private val capabilities: () -> Map<String, Any>,
    private val observePrivacy: (PrivacyInventory) -> Unit,
    private val inventoryReply: (AndroidVaultInventory) -> Map<String, Any>,
    private val acknowledge: (Any?) -> Map<String, Any>?,
) {
    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "vaultInventory" -> observe("inventory", call, result, inventory) { value ->
                // Privacy must observe the verified state before Dart can finish cold entry.
                observePrivacy(when (value.state) {
                    VaultInventoryState.EMPTY -> PrivacyInventory.EMPTY
                    VaultInventoryState.LOCKED -> PrivacyInventory.OCCUPIED
                    else -> PrivacyInventory.UNAVAILABLE
                })
                result.success(inventoryReply(value))
            }
            "vaultCapacityReached" -> observe("capacity", call, result, { runCatching { capacity() } }) { value ->
                value.fold(
                    onSuccess = { result.success(it) },
                    onFailure = { result.error("vault_storage", "Vault capacity is unavailable.", null) },
                )
            }
            "acknowledgeSetupInterruption" -> {
                val response = acknowledge(call.arguments)
                if (response == null) result.error("invalid_argument", "Invalid setup interruption acknowledgement.", null)
                else result.success(response)
            }
            "probeCapabilities" -> {
                if (call.arguments != null) {
                    result.success(unverifiedProbe("Capability probe takes no arguments."))
                } else {
                    worker.execute {
                        val response = runCatching { capabilities() }.getOrElse {
                            unverifiedProbe("Capability probe failed.")
                        }
                        ui.execute { result.success(response) }
                    }
                }
            }
            else -> return false
        }
        return true
    }

    private fun <T> observe(
        subject: String,
        call: MethodCall,
        result: MethodChannel.Result,
        inspect: () -> T,
        publish: (T) -> Unit,
    ) {
        val refused = refusal()
        when {
            call.arguments != null -> result.error("invalid_argument", "Vault $subject takes no arguments.", null)
            refused == VaultFailureCode.STORAGE -> result.error("vault_storage", "Custody cleanup was not confirmed.", null)
            refused != null -> result.error("vault_busy", "Vault $subject is unavailable now.", null)
            else -> {
                val ticket = admission.ticket()
                val storageTicket = storage.observationTicket()
                worker.execute {
                    val value = inspect()
                    ui.execute {
                        val stale = refusal()
                        when {
                            stale == VaultFailureCode.STORAGE -> result.error("vault_storage", "Custody cleanup was not confirmed.", null)
                            stale != null || !admission.isCurrent(ticket) || storageTicket == null ||
                                !storage.isObservationCurrent(storageTicket) ->
                                result.error("vault_inactive", "Vault $subject was interrupted.", null)
                            else -> publish(value)
                        }
                    }
                }
            }
        }
    }

    private fun unverifiedProbe(reason: String): Map<String, Any> =
        linkedMapOf(
            "platform" to "android",
            "status" to "unverified",
            "physicalValidation" to false,
            "details" to listOf(reason),
            "profiles" to
                listOf("android-strongbox", "android-tee").map { id ->
                    ProfileResult(
                        id = id,
                        status = ProbeStatus.UNVERIFIED,
                        securityLevel = SecurityLevel.UNVERIFIED,
                        hardwareAuthentication = false,
                        reason = reason,
                    ).toMap()
                },
        )
}
