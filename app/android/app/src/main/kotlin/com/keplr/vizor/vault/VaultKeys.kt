package com.keplr.vizor.vault

import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyInfo
import android.security.keystore.KeyProperties
import java.security.KeyStore
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.SecretKeyFactory

internal class VaultWrappingKey(val key: SecretKey, val observation: VaultKeyObservation)

internal fun inspectNewVaultKey(
    key: SecretKey,
    inspect: (SecretKey) -> VaultWrappingKey,
    deleteAndConfirm: () -> Boolean,
): VaultWrappingKey {
    try { return inspect(key) }
    catch (failure: Exception) {
        val absent = try { deleteAndConfirm() }
            catch (_: Exception) { false }
        if (!absent) throw VaultFailure(VaultFailureCode.STORAGE)
        throw failure
    }
}

internal interface VaultKeys {
    fun contains(): Boolean
    /// Exactly one known alias exists and it is the alias named by `form`.
    fun containsExactly(form: AndroidVaultStorageForm): Boolean = contains()
    fun generate(profile: AndroidVaultProfile): VaultWrappingKey
    fun load(): VaultWrappingKey
    fun load(form: AndroidVaultStorageForm): VaultWrappingKey = load()
    fun observationForInventory(): VaultKeyObservation = load().observation
    fun observationForInventory(form: AndroidVaultStorageForm): VaultKeyObservation = load(form).observation
    fun deleteCreated(key: VaultWrappingKey)
}

internal interface MultiWalletRootKeys : VaultKeys, VaultRemovalKeys

internal class SystemVaultKeys(
    private val ALIAS: String,
) : MultiWalletRootKeys {
    private val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }

    // AndroidKeyStore metadata existence can fold provider failures into false.
    // A key lookup preserves non-missing failures; never turn those into deletion permission.
    private fun readKey(source: KeyStore = store): java.security.Key? = try {
        source.getKey(ALIAS, null)
    } catch (_: Exception) {
        throw VaultFailure(VaultFailureCode.UNAVAILABLE)
    }

    override fun contains(): Boolean = readKey() != null
    override fun containsExactly(form: AndroidVaultStorageForm): Boolean =
        form.network == VaultNetwork.MAINNET && contains()

    // Explicit removal retires only current app-owned network aliases.
    override fun deleteFixed() { val fresh = freshStore(); fresh.deleteEntry(ALIAS) }
    override fun requireAbsent() {
        val fresh = freshStore()
        if (readKey(fresh) != null) throw VaultFailure(VaultFailureCode.STORAGE)
    }
    private fun freshStore() = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }

    override fun generate(profile: AndroidVaultProfile): VaultWrappingKey {
        if (Build.VERSION.SDK_INT < 31) throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        if (contains()) throw VaultFailure(VaultFailureCode.ALREADY_EXISTS)
        val spec = KeyGenParameterSpec.Builder(
            ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setKeySize(256)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setRandomizedEncryptionRequired(true)
            .setUserAuthenticationRequired(false)
            .setIsStrongBoxBacked(profile == AndroidVaultProfile.STRONGBOX)
            .build()
        val key = KeyGenerator.getInstance("AES", "AndroidKeyStore")
            .apply { init(spec) }.generateKey()
        // The global creation lock and absent-alias precondition prove this
        // alias was created here and has not escaped to any caller yet.
        return inspectNewVaultKey(key, ::inspect) {
            store.deleteEntry(ALIAS)
            readKey() == null
        }
    }

    override fun load(): VaultWrappingKey = load(AndroidVaultStorageForm.bound(AndroidVaultProfile.TEE, VaultNetwork.MAINNET))

    override fun load(form: AndroidVaultStorageForm): VaultWrappingKey {
        form.requireBoundTo(VaultNetwork.MAINNET)
        val loaded = readKey() ?: throw VaultFailure(VaultFailureCode.MISSING)
        val key = loaded as? SecretKey ?: throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        return inspect(key)
    }

    override fun observationForInventory(): VaultKeyObservation =
        load().observation

    override fun observationForInventory(form: AndroidVaultStorageForm): VaultKeyObservation =
        load(form).observation

    override fun deleteCreated(key: VaultWrappingKey) {
        // The store's process-wide lock excludes every other creator. Never
        // delete a pre-existing key, and never repair a committed vault here.
        if (store.getKey(ALIAS, null) == key.key) store.deleteEntry(ALIAS)
    }

    private fun inspect(key: SecretKey): VaultWrappingKey {
        if (Build.VERSION.SDK_INT < 31 || key.algorithm != "AES") {
            throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        }
        val info = SecretKeyFactory.getInstance("AES", "AndroidKeyStore")
            .getKeySpec(key, KeyInfo::class.java) as KeyInfo
        val exported = key.encoded
        val nonExportable = exported == null
        exported?.fill(0)
        return VaultWrappingKey(key, VaultKeyObservation(
            apiLevel = Build.VERSION.SDK_INT,
            securityLevel = info.securityLevel,
            keySize = info.keySize,
            purposes = info.purposes,
            blockModes = info.blockModes.toSet(),
            encryptionPaddings = info.encryptionPaddings.toSet(),
            generated = info.origin == KeyProperties.ORIGIN_GENERATED,
            nonExportable = nonExportable,
            authenticationRequired = info.isUserAuthenticationRequired,
            authenticationTypes = info.userAuthenticationType,
            authenticationValiditySeconds = info.userAuthenticationValidityDurationSeconds,
            hardwareAuthentication = info.isUserAuthenticationRequirementEnforcedBySecureHardware,
            onBodyReuse = info.isUserAuthenticationValidWhileOnBody,
        ))
    }
}
