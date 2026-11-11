package com.chainapsis.seal

import android.content.Context
import java.nio.ByteBuffer
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.attribute.BasicFileAttributes
import java.util.concurrent.atomic.AtomicBoolean
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec

/** Distinct encrypted root record, not an 80-byte seed envelope. */
internal class WalletRootEnvelope(val profile: AndroidVaultProfile, val iv: ByteArray, val ciphertext: ByteArray) : AutoCloseable {
    fun encode(): ByteArray = ByteBuffer.allocate(103).put(MAGIC).putShort(1).put(profile.tag).put(iv).put(ciphertext).array()
    override fun close() { iv.fill(0);ciphertext.fill(0) }
    companion object {
        private val MAGIC="VVROOT01".encodeToByteArray()
        fun aad(profile: AndroidVaultProfile): ByteArray = MAGIC+byteArrayOf(0,1,profile.tag)+"vault.multi-wallet.root.v1".encodeToByteArray()
        fun parse(bytes: ByteArray): WalletRootEnvelope {
            if (bytes.size!=103 || !bytes.copyOfRange(0,8).contentEquals(MAGIC) || bytes[8]!=0.toByte() || bytes[9]!=1.toByte()) throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
            return WalletRootEnvelope(AndroidVaultProfile.fromTag(bytes[10]),bytes.copyOfRange(11,23),bytes.copyOfRange(23,103))
        }
    }
}

internal fun walletRefusal(reply: WalletReply): VaultFailure = when(reply.outcome) {
    1 -> VaultFailure(VaultFailureCode.PASSCODE_MISMATCH)
    2 -> VaultFailure(VaultFailureCode.PASSCODE_UNAVAILABLE)
    3 -> VaultFailure(VaultFailureCode.WALLET_FULL)
    4 -> VaultFailure(VaultFailureCode.PASSCODE_DELAYED,waitMs=reply.waitMs)
    6 -> VaultFailure(VaultFailureCode.CANCELLED)
    7 -> VaultFailure(VaultFailureCode.BUSY)
    8 -> VaultFailure(VaultFailureCode.INVALID_INPUT)
    else -> VaultFailure(VaultFailureCode.STORAGE)
}

/** Root fetch stays per-operation and OS-credential-bound. Nothing here is a PIN fallback. */
internal class AndroidMultiWalletStore(
    private val context: Context,
    private val owner: AndroidVaultStorageGate.Owner,
    private val keys: SystemVaultKeys = SystemVaultKeys(ROOT_ALIAS),
    private val files: AndroidWalletFiles = filesForApp(context),
    private val native: VaultNativeAccess = DirectVaultNativeAccess,
) : VaultProtectedStore {
    private fun requireKey(profile: AndroidVaultProfile): VaultWrappingKey {
        val key=keys.load(AndroidVaultStorageForm.bound(profile,VaultNetwork.MAINNET))
        if (!AndroidVaultPolicy.accepts(profile,key.observation)) throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        return key
    }
    private fun prepareRootRead(): Pair<Cipher,WalletRootEnvelope> {
        val bytes=files.rootRecord() ?: throw VaultFailure(VaultFailureCode.CUSTODY_MISSING)
        val envelope=try{WalletRootEnvelope.parse(bytes)}finally{bytes.fill(0)}
        try {
            val key=requireKey(envelope.profile)
            val cipher=Cipher.getInstance("AES/GCM/NoPadding").apply {init(Cipher.DECRYPT_MODE,key.key,GCMParameterSpec(128,envelope.iv))}
            return cipher to envelope
        }catch(failure:Exception){envelope.close();throw failure}
    }
    private fun rootAfterAuth(authenticated: Cipher?, cipher: Cipher, envelope: WalletRootEnvelope): ByteArray {
        if(authenticated !== cipher)throw VaultFailure(VaultFailureCode.DENIED)
        cipher.updateAAD(WalletRootEnvelope.aad(envelope.profile))
        val root=try{cipher.doFinal(envelope.ciphertext)}catch(failure:Exception){throw VaultFailure(protectedCustodyFailureCode(failure))}
        try {
            if(root.size!=64)throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
            WalletNative.call(8,root).use {if(it.outcome!=0)throw walletRefusal(it)}
            return root
        }catch(failure:Exception){root.fill(0);throw failure}
    }
    private fun ensureDocument(root: ByteArray, lifetime:AndroidVaultLifetime,ticket:AndroidVaultLifetime.Ticket) {
        if(files.snapshot().document!=null)return
        val id=root.copyOfRange(16,32)
        // A verified root-only remnant is reusable. Stage-0 publication may have
        // completed before the process stopped; authenticate before reconciling it.
        files.reconcileAuthenticated(files.snapshot(),true)
        files.confirmRootIfPrepared(id)
        WalletNative.call(1,root).use {empty ->
            if(empty.outcome!=0)throw walletRefusal(empty)
            lifetime.commit(ticket){
                if(!owner.isCurrent)throw VaultFailure(VaultFailureCode.CANCELLED)
                files.createDocument(empty.document,id)
            }
        }
    }
    private fun perform(root:ByteArray,kind:Int,pin:ByteArray,authorization:ByteArray,
                        lifetime:AndroidVaultLifetime,ticket:AndroidVaultLifetime.Ticket,beforeDocumentCommit:()->Unit={}): WalletReply {
        var documentChanged=false
        try {
        lifetime.requireActive(ticket)
        val initial=files.snapshot();val document=initial.document ?: throw VaultFailure(VaultFailureCode.CUSTODY_MISSING)
        WalletNative.call(8,root,document).use{if(it.outcome!=0)throw walletRefusal(it)}
        files.reconcileAuthenticated(initial,true)
        WalletNative.call(2,root,document,initial.counter?:ByteArray(0),ByteArray(0),ByteArray(0),WalletNative.clock(context),authorization,byteArrayOf(kind.toByte())).use {reserved ->
            if(reserved.counter.isNotEmpty()) lifetime.commit(ticket){files.checkpoint(initial,reserved.counter){owner.isCurrent&&lifetime.isActive(ticket)}}
            if(reserved.outcome!=0)throw walletRefusal(reserved)
            var finished=false
            try {
            val checkpoint=files.snapshot()
            lifetime.requireActive(ticket)
            WalletNative.call(3,root,document,checkpoint.counter?:ByteArray(0),pin,ByteArray(0),WalletNative.clock(context),reserved.token).use {prepared ->
                if(prepared.outcome!=7)throw walletRefusal(prepared)
                val stored=lifetime.commit(ticket){
                    if(!prepared.document.contentEquals(checkpoint.document)){documentChanged=true;beforeDocumentCommit()}
                    files.commit(checkpoint,prepared.document,prepared.counter){owner.isCurrent&&lifetime.isActive(ticket)}
                }
                val result=acknowledge(prepared.token,stored,lifetime,ticket)
                finished=true
                return result
            }
            } finally { if(!finished && !WalletNative.cancel(reserved.token)) throw VaultFailure(VaultFailureCode.STORAGE) }
        }
        }catch(error:Exception){
            if(documentChanged){files.latchUncertainty();WalletNative.lock();throw VaultFailure(VaultFailureCode.STORAGE)}
            throw error
        }
    }
    private fun acknowledge(handle:ByteArray,stored:AndroidWalletFiles.Snapshot,lifetime:AndroidVaultLifetime,ticket:AndroidVaultLifetime.Ticket):WalletReply {
        while(true){
            lifetime.requireActive(ticket)
            val reply=WalletNative.call(4,ByteArray(0),stored.document?:ByteArray(0),stored.counter?:ByteArray(0),ByteArray(0),ByteArray(0),ByteArray(0),handle)
            if(reply.outcome!=7)return reply
            reply.close();Thread.sleep(10)
        }
    }
    override fun prepareCreation(profile:AndroidVaultProfile,passcode:ByteArray):VaultProtectedCreation {
        if(passcode.size!=6 || passcode.any{it.toInt() !in 48..57})throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        val use=owner.acquireUse()
        try {
            val rootRecord=files.rootRecord()
            if(rootRecord!=null){
                rootRecord.fill(0)
                val (cipher,envelope)=prepareRootRead()
                return Creation(cipher,envelope.profile,envelope,null,null,passcode.copyOf(),use)
            }
            if(files.snapshot().document!=null)throw VaultFailure(VaultFailureCode.CUSTODY_MISSING)
            if(keys.contains()){
                // Only a wrapping key with no root/document can be a failed first creation.
                files.clearPrepareOnly(false);keys.deleteFixed();keys.requireAbsent()
            }
            val generated=WalletNative.call(0)
            try {
                if(generated.outcome!=0 || generated.extra.size!=64)throw walletRefusal(generated)
                files.prepareRoot(generated.extra.copyOfRange(16,32))
                val key=keys.generate(profile)
                if(!AndroidVaultPolicy.accepts(profile,key.observation))throw VaultFailure(VaultFailureCode.UNAVAILABLE)
                val cipher=Cipher.getInstance("AES/GCM/NoPadding").apply{init(Cipher.ENCRYPT_MODE,key.key)}
                return Creation(cipher,profile,null,generated,key,passcode.copyOf(),use)
            }catch(failure:Exception){generated.close();throw failure}
        }catch(failure:Exception){use.close();throw failure}
    }
    private inner class Creation(
        override val cipher:Cipher,private val profile:AndroidVaultProfile,private val envelope:WalletRootEnvelope?,
        private val generated:WalletReply?,private val generatedKey:VaultWrappingKey?,private val pin:ByteArray,
        private val use:AndroidVaultStorageGate.Use,
    ):VaultProtectedCreation {
        override val commitsViewing=true
        private val consumed=AtomicBoolean(false)
        private val published=AtomicBoolean(false)
        override val durableMutation get()=published.get()
        override fun confirmAndPersist(authenticated:Cipher?,token:ByteArray,answers:ByteArray,lifetime:AndroidVaultLifetime,ticket:AndroidVaultLifetime.Ticket,viewingToken:ByteArray?):ByteArray =
            finish(authenticated,lifetime,ticket,viewingToken,false){native.confirm(token,answers)}
        override fun completeRestoreAndPersist(authenticated:Cipher?,token:ByteArray,lifetime:AndroidVaultLifetime,ticket:AndroidVaultLifetime.Ticket,viewingToken:ByteArray?):ByteArray =
            finish(authenticated,lifetime,ticket,viewingToken,true){native.completeRestore(token)}
        private fun finish(authenticated:Cipher?,lifetime:AndroidVaultLifetime,ticket:AndroidVaultLifetime.Ticket,viewingToken:ByteArray?,restored:Boolean,consumeDraft:()->ByteArray):ByteArray {
            if(!consumed.compareAndSet(false,true))throw VaultFailure(VaultFailureCode.CANCELLED)
            var root:ByteArray?=null
            try {
                lifetime.requireActive(ticket)
                if(authenticated !== cipher)throw VaultFailure(VaultFailureCode.DENIED)
                root=if(envelope!=null)rootAfterAuth(authenticated,cipher,envelope) else{
                    val value=generated?.extra?:throw VaultFailure(VaultFailureCode.NATIVE)
                    cipher.updateAAD(WalletRootEnvelope.aad(profile))
                    val encrypted=cipher.doFinal(value)
                    try {
                        WalletRootEnvelope(profile,cipher.iv.copyOf(),encrypted.copyOf()).use{wrapped ->
                            val record=wrapped.encode();try{lifetime.commit(ticket){files.createRootRecord(record);files.finishRoot(value.copyOfRange(16,32))}}finally{record.fill(0)}
                        }
                    }finally{encrypted.fill(0)}
                    value.copyOf()
                }
                ensureDocument(root,lifetime,ticket)
                // The draft remains live for duplicate/delay retries. Full capacity is a terminal refusal before material consumption.
                perform(root,6,pin,ByteArray(0),lifetime,ticket).use {checked ->
                    if(checked.outcome!=0)throw walletRefusal(checked)
                    pin.fill(0)
                    try {
                    val material=nativePayload(consumeDraft(),80)
                    try {
                        val snapshot=files.snapshot()
                        WalletNative.call(9,root,snapshot.document?:ByteArray(0),snapshot.counter?:ByteArray(0),ByteArray(0),material,ByteArray(0),checked.token,
                            byteArrayOf(if(restored)2 else 1)+VaultSetupMonth.local().toByteArray(Charsets.US_ASCII)).use {prepared ->
                            if(prepared.outcome!=7)throw walletRefusal(prepared)
                            val stored=lifetime.commit(ticket){
                                published.set(true)
                                files.commit(snapshot,prepared.document,prepared.counter){owner.isCurrent&&lifetime.isActive(ticket)}
                            }
                            acknowledge(prepared.token,stored,lifetime,ticket).use{if(it.outcome!=0)throw walletRefusal(it)}
                        }
                    }finally{material.fill(0)}
                    }finally{if(!WalletNative.cancel(checked.token))throw VaultFailure(VaultFailureCode.STORAGE)}
                }
                return ByteArray(0)
            }catch(failure:Exception){if(published.get()){files.latchUncertainty();WalletNative.lock();throw VaultFailure(VaultFailureCode.STORAGE)};throw failure}
            finally{root?.fill(0);pin.fill(0);viewingToken?.fill(0)}
        }
        override fun close(){
            pin.fill(0);envelope?.close();generated?.close()
            try{
                if(generatedKey!=null && files.rootRecord()==null && files.snapshot().document==null){
                    keys.deleteCreated(generatedKey);files.clearPrepareOnly(false)
                }
            }catch(failure:Exception){use.block();throw failure}finally{use.close()}
        }
    }
    private fun readOperation(body:(ByteArray)->ByteArray):VaultProtectedRead {
        val use=owner.acquireUse()
        try {
            val snapshot=files.snapshot();val (cipher,envelope)=prepareRootRead()
            return object:VaultProtectedRead{
                override val cipher=cipher
                private val closed=AtomicBoolean(false)
                override fun finish(authenticated:Cipher?,lifetime:AndroidVaultLifetime,ticket:AndroidVaultLifetime.Ticket):ByteArray{
                    if(!closed.compareAndSet(false,true))throw VaultFailure(VaultFailureCode.CANCELLED)
                    lifetime.requireActive(ticket)
                    val root=rootAfterAuth(authenticated,cipher,envelope)
                    try{
                        if(!owner.isCurrent || !sameDocument(snapshot,files.snapshot()))throw VaultFailure(VaultFailureCode.CANCELLED)
                        return bodyWithLifetime(root,lifetime,ticket,body)
                    }finally{root.fill(0)}
                }
                override fun close(){closed.set(true);envelope.close();use.close()}
            }
        }catch(failure:Exception){use.close();throw failure}
    }
    private fun bodyWithLifetime(root:ByteArray,lifetime:AndroidVaultLifetime,ticket:AndroidVaultLifetime.Ticket,body:(ByteArray)->ByteArray):ByteArray{
        lifetime.requireActive(ticket)
        val result=body(root)
        if(!owner.isCurrent || !lifetime.isActive(ticket)){result.fill(0);lifetime.requireActive(ticket);throw VaultFailure(VaultFailureCode.CANCELLED)}
        return result
    }
    private fun selectedRead(body:(ByteArray)->ByteArray):VaultProtectedRead = readOperation {root ->
        val document=files.snapshot().document?:throw VaultFailure(VaultFailureCode.CUSTODY_MISSING)
        WalletNative.call(5,root,document).use {selected ->
            if(selected.outcome!=0 || selected.extra.size!=80)throw walletRefusal(selected)
            if(native.validate(selected.extra)!=0)throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
            body(selected.extra)
        }
    }
    override fun preparePhraseReveal(handle:ByteArray)=selectedRead{nativePayload(native.revealPhrase(handle,it))}
    override fun prepareSigning(lease:ByteArray)=selectedRead{nativePayload(native.finish(lease,it))}
    override fun prepareSharedSpendSigning(lease:ByteArray)=selectedRead{payload->direct(payload){nativePayload(native.spendFinish(lease,it))}}
    override fun prepareIndependentBatchSigning(lease:ByteArray)=selectedRead{payload->direct(payload){nativePayload(native.independentBatchFinish(lease,it))}}
    override fun prepareRoundSigning(lease:ByteArray,terminal:ByteArray,onPublished:()->Unit)=selectedRead{payload->direct(payload){
        val packet=native.roundFinish(lease,terminal,it);if(packet.size>=4&&ByteBuffer.wrap(packet).int==0)onPublished();nativePayload(packet)
    }}
    override fun prepareNetworkEntry(token:ByteArray)=selectedRead{checkStatus(native.networkPrepare(token,it));ByteArray(0)}
    override fun prepareViewingInstall(token:ByteArray)=selectedRead{payload->direct(payload){checkStatus(native.viewingInstallPrepare(token,it));token.copyOf()}}
    override fun preparePassphraseOpen(token:ByteArray)=selectedRead{payload->direct(payload){checkStatus(native.passphrasePrepare(token,it));ByteArray(0)}}
    override fun preparePresentation(name:ByteArray,avatar:Int):VaultProtectedRead {
        if(name.size>128||avatar !in 0..15)throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        val use=owner.acquireUse();val bytes=name.copyOf()
        try{
            val (cipher,envelope)=prepareRootRead()
            return object:VaultProtectedRead{
                override val cipher=cipher
                private val changed=AtomicBoolean(false)
                override val durableMutation get()=changed.get()
                private val consumed=AtomicBoolean(false)
                override fun finish(authenticated:Cipher?,lifetime:AndroidVaultLifetime,ticket:AndroidVaultLifetime.Ticket):ByteArray{
                    if(!consumed.compareAndSet(false,true))throw VaultFailure(VaultFailureCode.CANCELLED)
                    lifetime.requireActive(ticket);val root=rootAfterAuth(authenticated,cipher,envelope)
                    try{
                        val snapshot=files.snapshot()
                        WalletNative.call(8,root,snapshot.document?:ByteArray(0)).use{if(it.outcome!=0)throw walletRefusal(it)}
                        files.reconcileAuthenticated(snapshot,true)
                        WalletNative.call(12,root,snapshot.document?:ByteArray(0),snapshot.counter?:ByteArray(0),ByteArray(0),bytes,ByteArray(0),ByteArray(0),byteArrayOf(avatar.toByte())).use {prepared->
                            if(prepared.outcome!=7)throw walletRefusal(prepared)
                            try{
                                val stored=lifetime.commit(ticket){changed.set(true);files.commit(snapshot,prepared.document,prepared.counter){owner.isCurrent&&lifetime.isActive(ticket)}}
                                acknowledge(prepared.token,stored,lifetime,ticket).use{if(it.outcome!=0)throw walletRefusal(it)}
                                return ByteArray(0)
                            }finally{if(!WalletNative.cancel(prepared.token))throw VaultFailure(VaultFailureCode.STORAGE)}
                        }
                    }catch(error:Exception){if(changed.get()){files.latchUncertainty();WalletNative.lock();throw VaultFailure(VaultFailureCode.STORAGE)};throw error}
                    finally{root.fill(0);bytes.fill(0)}
                }
                override fun close(){bytes.fill(0);envelope.close();use.close()}
            }
        }catch(error:Exception){bytes.fill(0);use.close();throw error}
    }
    override fun prepareWalletAction(kind:Int,passcode:ByteArray,authorization:ByteArray):VaultProtectedRead {
        if(kind !in setOf(1,3,4,5)||passcode.size!=6||passcode.any{it.toInt() !in 48..57})throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        // The action wrapper supplies its active ticket; this method is wired below as a
        // separate read operation rather than routing root bytes into a signing primitive.
        return actionRead(kind,passcode,authorization)
    }
    private fun actionRead(kind:Int,pin:ByteArray,authorization:ByteArray):VaultProtectedRead {
        val use=owner.acquireUse();val digits=pin.copyOf();val auth=authorization.copyOf()
        try{
            val (cipher,envelope)=prepareRootRead()
            return object:VaultProtectedRead{
                override val cipher=cipher;private val consumed=AtomicBoolean(false)
                private val changed=AtomicBoolean(false)
                override val durableMutation get()=changed.get()
                override fun finish(authenticated:Cipher?,lifetime:AndroidVaultLifetime,ticket:AndroidVaultLifetime.Ticket):ByteArray{
                    if(!consumed.compareAndSet(false,true))throw VaultFailure(VaultFailureCode.CANCELLED)
                    lifetime.requireActive(ticket);val root=rootAfterAuth(authenticated,cipher,envelope)
                    try{return perform(root,kind,digits,auth,lifetime,ticket){changed.set(true)}.use{ByteBuffer.allocate(44).putInt(it.outcome).putLong(it.waitMs).put(it.token).array()}}
                    finally{root.fill(0);digits.fill(0);auth.fill(0)}
                }
                override fun close(){digits.fill(0);auth.fill(0);envelope.close();use.close()}
            }
        }catch(failure:Exception){digits.fill(0);auth.fill(0);use.close();throw failure}
    }
    private fun sameDocument(a:AndroidWalletFiles.Snapshot,b:AndroidWalletFiles.Snapshot)=a.document!=null&&b.document!=null&&a.document.contentEquals(b.document)
    private fun <T> direct(payload:ByteArray,body:(ByteBuffer)->T):T{
        val buffer=ByteBuffer.allocateDirect(payload.size);buffer.put(payload).flip()
        return try{body(buffer)}finally{buffer.clear();repeat(buffer.capacity()){buffer.put(0)};buffer.clear()}
    }
    private fun checkStatus(status:Int){if(status!=0)throw VaultFailure(when(status){11->VaultFailureCode.NETWORK_MISMATCH;5->VaultFailureCode.EXPIRED;2,6,15->VaultFailureCode.CANCELLED;4->VaultFailureCode.BUSY;21->VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED;22->VaultFailureCode.UNSUPPORTED_REQUEST;23->VaultFailureCode.UNSUPPORTED_VERSION;26->VaultFailureCode.ROUND_CONTINUATION_UNAVAILABLE;else->VaultFailureCode.NATIVE})}
    private fun nativePayload(packet:ByteArray,exact:Int?=null):ByteArray=try{
        if(packet.size<4||packet.size>70*1024)throw VaultFailure(VaultFailureCode.NATIVE)
        checkStatus(ByteBuffer.wrap(packet).int)
        if(exact!=null&&packet.size!=exact+4)throw VaultFailure(VaultFailureCode.NATIVE)
        packet.copyOfRange(4,packet.size)
    }finally{packet.fill(0)}
    companion object {
        const val ROOT_ALIAS="com.chainapsis.seal.multi-wallet.root.v1"
        fun filesForApp(context:Context)=AndroidWalletFiles(context.noBackupFilesDir.toPath().resolve("vault-root-v1"))
        fun inventory(context:Context):AndroidVaultInventory=try{
            val files=filesForApp(context);val keys=SystemVaultKeys(ROOT_ALIAS)
            val root=files.rootRecord()
            if(root==null){
                val state=files.classify(false)
                if(state==WalletOrphanState.DOCUMENT_ONLY)AndroidVaultInventory(VaultInventoryState.MISSING)
                else AndroidVaultInventory(VaultInventoryState.EMPTY)
            }else{
                val envelope=try{WalletRootEnvelope.parse(root)}finally{root.fill(0)}
                envelope.use{
                    val key=keys.load(AndroidVaultStorageForm.bound(it.profile,VaultNetwork.MAINNET))
                    if(!AndroidVaultPolicy.accepts(it.profile,key.observation))throw VaultFailure(VaultFailureCode.UNAVAILABLE)
                    val doc=files.snapshot().document
                    if(doc==null)AndroidVaultInventory(VaultInventoryState.EMPTY)
                    else WalletNative.call(7,ByteArray(0),doc).use{hint ->
                        if(hint.outcome!=0||hint.extra.size!=1)throw VaultFailure(VaultFailureCode.CORRUPT)
                        AndroidVaultInventory(if(hint.extra[0]==0.toByte())VaultInventoryState.EMPTY else VaultInventoryState.LOCKED,envelope.profile,true)
                    }
                }
            }
        }catch(_:Exception){AndroidVaultInventory(VaultInventoryState.UNAVAILABLE)}
    }
}
