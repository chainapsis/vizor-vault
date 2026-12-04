package com.keplr.vizor.vault

import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.TextView
import java.util.concurrent.atomic.AtomicLong

private val entryPresentationEpoch = AtomicLong(0)
internal fun nextWalletEntryPresentationEpoch(): Long = entryPresentationEpoch.incrementAndGet().also { check(it > 0) }

/** Presentation only: neither a native owner nor authority to open a wallet. */
internal class WalletEntryPresentationGate(val epoch: Long) {
    init { require(epoch > 0) }
    private var concealed = false
    private var opened: Boolean? = null
    private var surface: String? = null
    private var retired = false

    fun concealed() { concealed = true }
    fun completed(nativeOpened: Boolean) { if (!retired && opened == null) opened = nativeOpened }
    fun retire() { retired = true }
    fun rendered(reply: Any?) {
        if (retired) return
        val value = reply as? Map<*, *> ?: return
        val replyEpoch = when (val candidate = value["epoch"]) {
            is Int -> candidate.toLong()
            is Long -> candidate
            else -> return
        }
        if (value.keys != setOf("version", "epoch", "surface") ||
            value["version"] !is Int || value["version"] != 1 || replyEpoch != epoch) return
        val next = value["surface"]
        if (next == "home" || next == "entryFailure") surface = next as String
    }
    fun ready(): Boolean = !retired && concealed && opened != null &&
        (surface == "entryFailure" || (surface == "home" && opened == true))
    fun wantsHome(): Boolean = surface == "home"
}

/** Callback-free public waiting chrome; owns neither credentials nor Home readiness. */
internal class WalletEntryWaitingPlate private constructor(root: ViewGroup, canvas: Int) :
    FrameLayout(root.context), NativeAppearanceSurface {
    private var publicTitle: TextView? = null
    init {
        tag = "vault.wallet.entry.waiting"
        setBackgroundColor(canvas)
        isClickable = true
        isFocusableInTouchMode = true
        isSaveEnabled = false
        isSaveFromParentEnabled = false
        importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        importantForContentCapture = IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
        filterTouchesWhenObscured = true
    }
    override fun onAttachedToWindow() { super.onAttachedToWindow(); requestApplyInsets() }
    private val hiddenSiblings = mutableListOf<Pair<View, Int>>()
    fun adoptAccessibility(siblings: List<Pair<View, Int>>) {
        hiddenSiblings.addAll(siblings)
        siblings.forEach { (view, _) -> view.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS }
    }
    fun takeAccessibility(): List<Pair<View, Int>> = hiddenSiblings.toList().also { hiddenSiblings.clear() }
    fun restoreAccessibility() = takeAccessibility().forEach { (view, previous) -> view.importantForAccessibility = previous }

    override fun refreshNativeAppearance() {
        val style = NativeVizorStyle(context)
        setBackgroundColor(style.ground)
        publicTitle?.setTextColor(style.heading)
    }

    companion object {
        fun take(root: ViewGroup, title: TextView, mark: ImageView?, canvas: Int, chrome: View? = null): WalletEntryWaitingPlate? {
            val parent = root.parent as? ViewGroup ?: return null
            val origin = IntArray(2).also(parent::getLocationOnScreen)
            val plate = WalletEntryWaitingPlate(root, canvas)
            if (chrome != null) {
                val privacy = chrome.tag == "vault.wallet.unlock.privacy"
                if (!privacy) plate.setPadding(root.paddingLeft, root.paddingTop, root.paddingRight, root.paddingBottom)
                val followsIme = root is WalletPasswordOverlay && !privacy
                val floor = (16 * root.resources.displayMetrics.density + .5f).toInt()
                plate.setOnApplyWindowInsetsListener { view, insets ->
                    val types = android.view.WindowInsets.Type.systemBars() or
                        if (followsIme) android.view.WindowInsets.Type.ime() else 0
                    val edges = insets.getInsets(types)
                    if (!privacy) view.setPadding(edges.left, edges.top, edges.right, maxOf(edges.bottom, floor))
                    insets
                }
                (chrome.parent as? ViewGroup)?.removeView(chrome)
                plate.addView(chrome, LayoutParams(-1, -1))
                plate.stateDescription = root.resources.getString(R.string.native_wallet_finishing_message)
                return plate
            }
            // Move only these callback-free public views. No old container, input,
            // accessibility observer, countdown, or credential owner is retained.
            for (view in listOfNotNull(mark, title)) {
                val location = IntArray(2).also(view::getLocationOnScreen)
                val width = view.width
                val height = view.height
                (view.parent as? ViewGroup)?.removeView(view)
                view.animate().cancel()
                view.alpha = 1f
                view.translationX = 0f
                view.translationY = 0f
                view.isEnabled = false
                view.isClickable = false
                view.isFocusable = false
                view.setOnClickListener(null)
                view.setOnTouchListener(null)
                plate.addView(view, LayoutParams(width, height).apply {
                    leftMargin = location[0] - origin[0]
                    topMargin = location[1] - origin[1]
                })
                if (view === title) plate.publicTitle = title
            }
            return plate
        }
    }
}
