package com.chainapsis.seal

import android.app.Activity
import android.app.Instrumentation
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Bundle
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.FrameLayout
import org.json.JSONArray
import org.json.JSONObject
import java.nio.ByteBuffer
import java.nio.file.Files

/** Test APK only: actual Rust/JNI and Android ciphertext writer with public BIP39
 * fixtures. Root lives only in this test's RAM. No Keystore/auth bypass in product. */
class MultiWalletInstrumentation:Instrumentation() {
    private val rows=JSONArray()
    private var step="start"
    private lateinit var location:java.io.File
    private fun record(name:String,body:()->Unit){step=name;body();rows.put(JSONObject().put("name",name).put("pass",true))}
    override fun onCreate(arguments:Bundle?){super.onCreate(arguments);start()}
    override fun onStart(){
        val result=Bundle()
        try {
            check(targetContext.packageName=="com.chainapsis.seal.e2e")
            location=java.io.File(targetContext.noBackupFilesDir,"multi-wallet-phase2-${System.nanoTime()}").apply{mkdirs()}
            nativeFlow()
            keypad()
            val report=JSONObject().put("schema","vault.native.multi-wallet.phase2.v1").put("rows",rows)
                .put("notEstablished",JSONArray(listOf("OS credential authentication","hardware-backed root","power-loss durability","physical device")))
            java.io.File(location,"report.json").writeText(report.toString(2))
            result.putString("report",java.io.File(location,"report.json").absolutePath);result.putString("status","PASS")
            finish(Activity.RESULT_OK,result)
        }catch(_:Throwable){result.putString("status","FAIL");result.putString("step",step);finish(Activity.RESULT_CANCELED,result)}
    }
    private fun now()=WalletNative.clock(targetContext)
    private fun empty()=ByteArray(0)
    private fun nativeFlow(){
        check(WalletNative.lock())
        WalletNative.call(0).use {generated->
            check(generated.outcome==0&&generated.extra.size==64)
            val root=generated.extra
            val writer=AndroidWalletFiles(location.toPath().resolve("ciphertext"))
            val id=root.copyOfRange(16,32)
            writer.prepareRoot(id);writer.finishRoot(id)
            WalletNative.call(1,root).use{check(it.outcome==0);writer.createDocument(it.document,id)}
            fun attempt(kind:Int,pin:ByteArray,authorization:ByteArray=empty()):WalletReply {
                val snapshot=writer.snapshot()
                WalletNative.call(2,root,snapshot.document!!,snapshot.counter?:empty(),empty(),empty(),now(),authorization,byteArrayOf(kind.toByte())).use{reserved->
                    check(reserved.outcome==0)
                    val checkpoint=writer.checkpoint(snapshot,reserved.counter){true}
                    WalletNative.call(3,root,checkpoint.document!!,checkpoint.counter!!,pin,empty(),now(),reserved.token).use{prepared->
                        check(prepared.outcome==7)
                        val stored=writer.commit(checkpoint,prepared.document,prepared.counter){true}
                        return ack(prepared.token,stored)
                    }
                }
            }
            fun add(pin:ByteArray){
                check(WalletNative.lock())
                attempt(6,pin).use{checked->
                    check(checked.outcome==0)
                    val words=ByteArray(48);words[47]=102
                    val draft=NativeBridge.vaultRestore(words);words.fill(0)
                    check(draft.size==36&&ByteBuffer.wrap(draft).int==0)
                    val token=draft.copyOfRange(4,36);draft.fill(0)
                    val material=NativeBridge.vaultCompleteRestore(token);token.fill(0)
                    try{
                        check(material.size==84&&ByteBuffer.wrap(material).int==0)
                        val bytes=material.copyOfRange(4,84)
                        try{val snapshot=writer.snapshot()
                            WalletNative.call(9,root,snapshot.document!!,snapshot.counter!!,empty(),bytes,empty(),checked.token,byteArrayOf(2)+"2026-11".encodeToByteArray()).use{prepared->
                                check(prepared.outcome==7)
                                val stored=writer.commit(snapshot,prepared.document,prepared.counter){true}
                                ack(prepared.token,stored).use{check(it.outcome==0)}
                            }
                        }finally{bytes.fill(0)}
                    }finally{material.fill(0)}
                }
            }
            val first=byteArrayOf(48,49,50,51,52,53);val changed=byteArrayOf(49,50,51,52,53,54);val second=byteArrayOf(50,51,52,53,54,55)
            try {
                record("add-first-with-real-rust-and-durable-readback"){add(first);check(NativeBridge.viewingStatus()==0)}
                val binding=WalletPresentation.binding()
                record("change-without-retaining-entropy-between-native-inputs"){
                    attempt(3,first).use{old->check(old.outcome==0);attempt(4,changed,old.token).use{check(it.outcome==0)}}
                    check(binding.contentEquals(WalletPresentation.binding()))
                }
                record("lock-clears-key-and-presentation"){
                    check(WalletNative.lock());WalletNative.call(11).use{check(it.outcome==6)}
                }
                record("old-pin-refused-new-pin-opens"){
                    attempt(1,first).use{check(it.outcome==1)}
                    attempt(1,changed).use{check(it.outcome==0)}
                }
                record("add-and-switch-to-second-slot"){
                    add(second);check(!binding.contentEquals(WalletPresentation.binding()))
                }
                record("another-wallet-pin-cannot-delete-selection"){
                    val before=writer.snapshot().document!!
                    attempt(5,changed).use{check(it.outcome==1)}
                    check(before.contentEquals(writer.snapshot().document!!))
                }
                record("delete-selection-preserves-other-slot-and-root"){
                    attempt(5,second).use{check(it.outcome==0)}
                    WalletNative.call(7,empty(),writer.snapshot().document!!).use{check(it.outcome==0&&it.extra.single()==1.toByte())}
                    check(Files.isRegularFile(writer.directory.resolve("wallets.bin")))
                }
            }finally{first.fill(0);changed.fill(0);second.fill(0);WalletNative.lock()}
        }
    }
    private fun ack(token:ByteArray,snapshot:AndroidWalletFiles.Snapshot):WalletReply {
        repeat(100){
            val reply=WalletNative.call(4,empty(),snapshot.document!!,snapshot.counter!!,empty(),empty(),empty(),token)
            if(reply.outcome!=7)return reply
            reply.close();Thread.sleep(10)
        }
        error("bounded native ACK did not drain")
    }
    private fun descendants(view:View):List<View> = listOf(view)+if(view is ViewGroup)(0 until view.childCount).flatMap{descendants(view.getChildAt(it))}else emptyList()
    private fun keypad(){
        step="native-keypad"
        val activity=startActivitySync(Intent(targetContext,E2EMainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        try {
            for(compact in listOf(false,true))for(dark in listOf(false,true)){
                runOnMainSync {
                    val configuration=android.content.res.Configuration(activity.resources.configuration)
                    configuration.fontScale=if(compact)2f else 1f
                    @Suppress("DEPRECATION")
                    activity.resources.updateConfiguration(configuration,activity.resources.displayMetrics)
                    AppAppearance.write(activity,if(dark)AppAppearance.Theme.DARK else AppAppearance.Theme.LIGHT)
                    val parent=activity.findViewById<ViewGroup>(android.R.id.content)
                    val density=activity.resources.displayMetrics.density
                    val width=((if(compact)320 else 390)*density).toInt();val height=((if(compact)740 else 844)*density).toInt()
                    val profile="${if(compact)"320-200" else "390"}-${if(dark)"dark" else "light"}"
                    fun capture(view:WalletPasscodeOverlay,name:String){
                        NativeEntryMotion.cancel(view)
                        view.measure(View.MeasureSpec.makeMeasureSpec(width,View.MeasureSpec.EXACTLY),View.MeasureSpec.makeMeasureSpec(height,View.MeasureSpec.EXACTLY));view.layout(0,0,width,height)
                        val bitmap=Bitmap.createBitmap(width,height,Bitmap.Config.ARGB_8888)
                        view.draw(Canvas(bitmap));java.io.File(location,"$name-$profile.png").outputStream().use{bitmap.compress(Bitmap.CompressFormat.PNG,100,it)};bitmap.recycle()
                    }
                    fun screen(purpose:WalletPasscodePurpose)=WalletPasscodeOverlay(activity,purpose,
                        {pin,done->check(pin.size==6);done(Result.success(ByteArray(0)))},
                        {done->done(Result.success(Unit))},{},"Public fixture").also{it.present(parent)}
                    val set=screen(WalletPasscodePurpose.SET)
                    capture(set,"set")
                    val buttons=descendants(set).filterIsInstance<Button>()
                    for(digit in 1..6)buttons.single{it.text==digit.toString()}.performClick()
                    capture(set,"confirm");set.close()
                    val unlock=screen(WalletPasscodePurpose.UNLOCK)
                    capture(unlock,"unlock")
                    unlock.showFeedback(VaultFailure(VaultFailureCode.PASSCODE_MISMATCH));capture(unlock,"no-match")
                    unlock.showFeedback(VaultFailure(VaultFailureCode.PASSCODE_DELAYED,waitMs=30000));capture(unlock,"wait");unlock.close()
                    val remove=screen(WalletPasscodePurpose.DELETE);capture(remove,"delete");remove.close()
                    record("native-keypad-$profile"){}
                }
                waitForIdleSync()
            }
        }finally{runOnMainSync{activity.finish()}}
    }
}
