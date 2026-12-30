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
    private val refusal: (facts: Int) -> VaultFailureCode?,
    private val inventory: () -> AndroidVaultInventory,
    private val capacity: () -> Boolean,
    private val capabilities: () -> Map<String, Any>,
    private val observePrivacy: (PrivacyInventory) -> Unit,
    private val inventoryReply: (AndroidVaultInventory) -> Map<String, Any>,
    private val acknowledge: (Any?) -> Map<String, Any>?,
) {
    private fun AndroidVaultInventory.privacy() = when (state) {
        VaultInventoryState.EMPTY -> PrivacyInventory.EMPTY
        VaultInventoryState.LOCKED -> PrivacyInventory.OCCUPIED
        else -> PrivacyInventory.UNAVAILABLE
    }

    // The first Flutter inventory request can be refused before window focus. Flutter
    // retries after cover release, so native must be able to supply this fact alone.
    // A stale or busy observation is not evidence of unavailable storage.
    fun readPrivacyInventory(deliver: (PrivacyInventory?) -> Unit) {
        val denied = refusal(0)
        if (denied != null) {
            deliver(if (denied == VaultFailureCode.STORAGE) PrivacyInventory.UNAVAILABLE else null)
            return
        }
        val ticket = admission.ticket()
        val generation = storage.observationTicket() ?: return deliver(null)
        fun current() = admission.isCurrent(ticket) && storage.isObservationCurrent(generation)
        worker.execute {
            val observed = if (!current()) null else try {
                inventory().privacy()
            } catch (_: Exception) {
                PrivacyInventory.UNAVAILABLE
            }
            ui.execute {
                val valid = current()
                deliver(when (refusal(if (valid) 0 else AdmissionFact.STALE)) {
                    null -> if (valid) observed else null
                    VaultFailureCode.STORAGE -> PrivacyInventory.UNAVAILABLE
                    else -> null
                })
            }
        }
    }

    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "vaultInventory" -> observe("inventory", call, result, inventory) { value ->
                // Privacy must observe the verified state before Dart can finish cold entry.
                observePrivacy(value.privacy())
                result.success(inventoryReply(value))
            }
            "vaultCapacityReached" -> observe("capacity", call, result, { runCatching { capacity() } }) { value ->
                value.fold(
                    onSuccess = { result.success(it) },
                    onFailure = { failure ->
                        val code = (failure as? VaultFailure)?.code ?: VaultFailureCode.STORAGE
                        result.error(androidVaultChannelCode(code), "Vault capacity is unavailable.", null)
                    },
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

    /** Rust's storage reason keeps its own message; it is never reported as a busy owner. */
    private fun refuse(result: MethodChannel.Result, code: VaultFailureCode, message: String) = result.error(
        androidVaultChannelCode(code), if (code == VaultFailureCode.STORAGE) "Custody cleanup was not confirmed." else message, null)

    private fun <T> observe(
        subject: String,
        call: MethodCall,
        result: MethodChannel.Result,
        inspect: () -> T,
        publish: (T) -> Unit,
    ) {
        val refused = refusal(0)
        when {
            call.arguments != null -> result.error("invalid_argument", "Vault $subject takes no arguments.", null)
            refused != null -> refuse(result, refused, "Vault $subject is unavailable now.")
            else -> {
                val ticket = admission.ticket()
                val storageTicket = storage.observationTicket()
                worker.execute {
                    val value = inspect()
                    ui.execute {
                        val current = admission.isCurrent(ticket) && storageTicket != null && storage.isObservationCurrent(storageTicket)
                        val interrupted = refusal(if (current) 0 else AdmissionFact.STALE)
                        if (interrupted == null) publish(value)
                        else refuse(result, interrupted, "Vault $subject was interrupted.")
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
