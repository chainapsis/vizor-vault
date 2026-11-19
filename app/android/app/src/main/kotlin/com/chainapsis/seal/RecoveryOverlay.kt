package com.chainapsis.seal

import android.app.Activity
import android.app.AlertDialog
import android.app.Dialog
import android.content.Context
import android.content.res.Configuration
import android.content.res.ColorStateList
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Rect
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.graphics.drawable.StateListDrawable
import android.graphics.drawable.ShapeDrawable
import android.graphics.drawable.shapes.PathShape
import android.os.Looper
import android.text.Editable
import android.text.InputFilter
import android.text.InputType
import android.text.Spanned
import android.text.TextWatcher
import android.text.method.DigitsKeyListener
import android.util.TypedValue
import android.view.Gravity
import android.view.ActionMode
import android.view.ContextThemeWrapper
import android.view.DragEvent
import android.view.Menu
import android.view.MenuItem
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.Button
import android.widget.FrameLayout
import android.widget.EditText
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.HorizontalScrollView
import android.widget.ProgressBar
import android.widget.NumberPicker
import android.widget.TextView
import java.text.DateFormatSymbols
import java.time.YearMonth
import java.util.Locale

internal const val SECRET_INPUT_PRIVATE_IME_OPTIONS =
    "com.android.inputmethod.latin.noMicrophoneKey,com.google.android.inputmethod.latin.noMicrophoneKey"

/// A native modal mounted in the existing Activity. It creates no separate
/// Activity or saved state, clipboard, and Flutter never receive the recovery
/// words. Restore uses this overlay's hardened native EditText and system IME.
internal class AndroidRecoveryOverlay(
    private val activity: Activity,
    private val session: AndroidRecoverySession,
    private val profile: AndroidVaultProfile,
    private val coordinator: AndroidVaultCoordinator,
    private val idle: AndroidIdlePreferenceController? = null,
    private var completion: ((Result<Unit>) -> Unit)?,
) : FrameLayout(AppAppearance.themedContext(activity)), AutoCloseable {
    private enum class DiceMessage { TOO_FEW, BIASED, RESTART }
    private val dark = resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
    private val style = NativeVizorStyle(context)
    private val ground = style.ground
    private val base = style.base
    private val heading = style.heading
    private val body = style.body
    private val secondary = style.secondary
    private val errorInk = style.error
    private val buttonFill = style.control
    private val buttonInk = style.onControl
    private val disabledFill = style.raised
    private val regular = Typeface.createFromAsset(activity.assets, "flutter_assets/assets/fonts/Geist-Regular.ttf")
    private val medium = Typeface.createFromAsset(activity.assets, "flutter_assets/assets/fonts/Geist-Medium.ttf")
    private val semibold = Typeface.createFromAsset(activity.assets, "flutter_assets/assets/fonts/Geist-SemiBold.ttf")
    private val scroll = NativeEdgeFadeScrollView(context, ground)
    private val content = FrameLayout(context)
    private val column = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
    private var closeControl: View? = null
    private var closed = false
    private var passcodeOverlay:WalletPasscodeOverlay?=null
    private val submission = AndroidRecoverySubmission(session, profile, coordinator, ::retrySetup)
    private var inputTitle: TextView? = null
    private var positionChips: NativeRecoveryPositionChips? = null
    private var wordInputNumber: TextView? = null
    private var wordInputCard: LinearLayout? = null
    private var inputError: View? = null
    private var prefixView: View? = null
    private var prefixInput: EditText? = null
    private var updatingPrefixInput = false
    private var matches: LinearLayout? = null
    private var selectedWords: LinearLayout? = null
    private var entryHeader: LinearLayout? = null
    private var suggestionBar: HorizontalScrollView? = null
    private var primary: Button? = null
    private var keepCurrent: Button? = null
    private var setupRetryAction: (() -> Boolean)? = null
    private var setupRetryReason: VaultFailureCode? = null
    private var restoreError = false
    private var diceMessage: DiceMessage? = null
    private var diceCountView: TextView? = null
    private var diceMessageView: TextView? = null
    private var diceMessageBox: View? = null
    private val diceFaceControls = mutableListOf<Button>()
    private var diceUndoControl: Button? = null
    private var diceFinishControl: Button? = null
    private var walletStartHeightInput: EditText? = null
    private var walletStartHeightDraft: String? = null
    private var walletStartMode = -1
    private var walletStartConfirmedMonth: WalletStartChoice.Month? = null
    private var walletStartMonthDialog: Dialog? = null
    private var imeVisible = false
    private var revealHeading: TextView? = null
    private var revealRange: TextView? = null
    private val wakeOwner = Any()
    private val hiddenSiblings = mutableListOf<Pair<View, Int>>()
    private val wordPrivacyNotice = NativeWordPrivacyNotice()

    init {
        id = R.id.vault_native_recovery_overlay
        isSaveEnabled = false
        isSaveFromParentEnabled = false
        importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        importantForContentCapture = IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
        filterTouchesWhenObscured = true
        isClickable = true
        isFocusableInTouchMode = true
        accessibilityPaneTitle = resources.getString(R.string.native_recovery_setup_pane)
        setBackgroundColor(ground)
        nativeVizorWindowStyle(this, activity)
        setOnApplyWindowInsetsListener { _, insets ->
            val bars = insets.getInsets(android.view.WindowInsets.Type.systemBars())
            val ime = insets.getInsets(android.view.WindowInsets.Type.ime())
            imeVisible = insets.isVisible(android.view.WindowInsets.Type.ime())
            setPadding(bars.left, bars.top, bars.right, maxOf(bars.bottom, ime.bottom))
            post { keepRecoveryControlVisible() }
            insets
        }
        column.setPadding(dp(16), dp(20), dp(16), dp(32))
        column.id = View.generateViewId()
        scroll.isSaveEnabled = false
        scroll.isFillViewport = true
        content.addView(column, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        scroll.addView(content, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        addView(scroll, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        render()
    }

    fun present(parent: ViewGroup) {
        check(Looper.myLooper() == Looper.getMainLooper())
        repeat(parent.childCount) { index ->
            val child = parent.getChildAt(index)
            hiddenSiblings.add(child to child.importantForAccessibility)
            child.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        }
        wordPrivacyNotice.beforeReveal(parent)
        parent.addView(this, ViewGroup.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        updateKeepAwake()
        NativeEntryMotion.showContent(this)
        requestApplyInsets()
        requestFocus()
        if (session.phase == AndroidRecoverySession.Phase.REVEALING ||
            session.phase == AndroidRecoverySession.Phase.DICE_BASE) {
            requestAccessibilityFocus(revealHeading, session.phase)
        }
    }

    override fun close() = finish(failure(if (session.phase == AndroidRecoverySession.Phase.EXHAUSTED)
        VaultFailureCode.BACKUP_EXHAUSTED else VaultFailureCode.CANCELLED))

    fun handleBack(): Boolean {
        if (closed) return false
        passcodeOverlay?.let { return it.handleBack() }
        if (session.phase == AndroidRecoverySession.Phase.CONFIRMING && wordInputCard != null) {
            showWordsAgain()
            return true
        }
        if (imeVisible) {
            walletStartHeightInput?.windowToken?.let {
                activity.getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(it, 0)
            }
            imeVisible = false
            return true
        }
        when (session.phase) {
            AndroidRecoverySession.Phase.WALLET_START -> showRestoreReview()
            AndroidRecoverySession.Phase.RESTORE_REVIEW -> resumeWalletStart()
            else -> close()
        }
        return true
    }

    fun interrupt() = finish(failure(if (session.phase == AndroidRecoverySession.Phase.COMMITTING)
        VaultFailureCode.INACTIVE else VaultFailureCode.RECOVERY_INTERRUPTED))

    private fun updateKeepAwake() {
        val secretVisible = !closed && parent != null && session.phase in setOf(
            AndroidRecoverySession.Phase.DICE_BASE, AndroidRecoverySession.Phase.DICE_ENTRY,
            AndroidRecoverySession.Phase.ENTERING, AndroidRecoverySession.Phase.REVEALING,
            AndroidRecoverySession.Phase.CONFIRMING, AndroidRecoverySession.Phase.WALLET_START,
            AndroidRecoverySession.Phase.RESTORE_REVIEW, AndroidRecoverySession.Phase.READY_TO_PROTECT,
        )
        if (secretVisible) idle?.beginSecret(wakeOwner) else idle?.endSecret(wakeOwner)
    }

    override fun onDetachedFromWindow() {
        if (!closed) close()
        super.onDetachedFromWindow()
    }

    private fun render() {
        clearColumn()
        updateKeepAwake()
        setupRetryReason?.let {
            renderStatus(resources.getString(R.string.native_recovery_protecting_title),
                null, NativeVizorGlyph.LOCK, heading)
            pinPrimary(button(resources.getString(R.string.native_recovery_retry_action), true) {
                val action = setupRetryAction
                if (action != null && !closed) mutate {
                    setupRetryAction = null
                    setupRetryReason = null
                    primary?.isEnabled = false
                    if (action() && !closed) render()
                }
            }.apply { id = R.id.vault_native_recovery_primary; minHeight = dp(50) })
            return
        }
        when (session.phase) {
            AndroidRecoverySession.Phase.DICE_BASE -> renderDiceBase()
            AndroidRecoverySession.Phase.DICE_ENTRY -> renderDiceEntry()
            AndroidRecoverySession.Phase.REVEALING -> renderReveal()
            AndroidRecoverySession.Phase.ENTERING, AndroidRecoverySession.Phase.CONFIRMING -> renderInput()
            AndroidRecoverySession.Phase.WALLET_START -> renderWalletStart()
            AndroidRecoverySession.Phase.RESTORE_REVIEW -> renderRestoreReview()
            AndroidRecoverySession.Phase.READY_TO_PROTECT -> renderReadyToProtect()
            AndroidRecoverySession.Phase.EXHAUSTED -> renderExhaustedBackup()
            AndroidRecoverySession.Phase.COMMITTING -> {
                renderStatus(resources.getString(R.string.native_recovery_protecting_title),
                    null, NativeVizorGlyph.LOCK, heading)
            }
            AndroidRecoverySession.Phase.CLOSED -> Unit
        }
    }

    private fun renderDiceBase() {
        column.setPadding(dp(16), dp(20), dp(16), dp(16))
        revealHeading = mountRecoveryBar(R.string.native_recovery_dice_base_title, leading = true, action = ::close)
        column.addView(NativeVizorText(context, 16f, 24f).apply {
            text = resources.getString(R.string.native_recovery_dice_base_body)
            typeface = regular
            setTextColor(body)
        })
        column.addView(nativeRecoveryNotice(context, resources.getString(R.string.native_recovery_dice_base_note),
            NativeVizorGlyph.INFO, secondary), rowParams(12))
        column.addView(NativeSeedPhraseCard(activity, null,
            List(24) { WordView(it, inPhraseCard = true) }), rowParams(20))
        pinPrimary(button(resources.getString(R.string.native_recovery_dice_base_done), true) {
            mutate {
                session.finishDiceBasePreview()
                render()
                scroll.scrollTo(0, 0)
                requestAccessibilityFocus(revealHeading, session.phase)
            }
        }.apply { id = R.id.vault_native_recovery_primary })
    }

    private fun renderDiceEntry() {
        revealHeading = addTaskHeading(resources.getString(R.string.native_recovery_dice_title), bodyTitle = true)
        column.addView(text(
            resources.getString(R.string.native_recovery_dice_body),
            16f, regular, body, 12,
        ))
        revealRange = text(resources.nativeFormat(
            R.string.native_recovery_dice_count,
            session.diceCount,
            AndroidRecoverySession.MIN_DICE_ROLLS,
        ), 18f,
            semibold, heading, 0).apply {
            isFocusable = true
            accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_POLITE
        }.also {
            diceCountView = it
        }
        val countRow = LinearLayout(context).apply {
            orientation = if (resources.configuration.fontScale >= 1.3f) LinearLayout.VERTICAL else LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        countRow.addView(diceCountView, if (countRow.orientation == LinearLayout.HORIZONTAL)
            LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f) else rowParams(0))
        diceUndoControl = button(resources.getString(R.string.native_recovery_dice_undo), false) {
            mutate { diceMessage = null; session.undoDice(); updateDiceEntryState() }
        }.apply { id = R.id.vault_native_recovery_dice_undo }
            .also { countRow.addView(it, LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT)) }
        column.addView(countRow, rowParams(16))
        diceMessageView = text("", 14f, medium, heading, 0).apply {
            lineBoxSp = 20f
            accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_ASSERTIVE
        }
        diceMessageBox = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL; visibility = View.GONE
            addView(nativeVizorGlyph(context, NativeVizorGlyph.WARNING, style.warning),
                LinearLayout.LayoutParams(dp(18), dp(18)).apply { marginEnd = dp(10) })
            addView(diceMessageView, LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
        }.also { column.addView(it, rowParams(12)) }
        listOf(listOf(1, 2, 3), listOf(4, 5, 6)).forEach { faces ->
            val row = LinearLayout(context).apply { orientation = LinearLayout.HORIZONTAL }
            faces.forEach { face ->
                val key = button(face.toString(), false) {
                    mutate {
                        diceMessage = null
                        session.appendDice(face)
                        updateDiceEntryState()
                    }
                }.apply {
                    typeface = style.title; fontFeatureSettings = "lnum"; textSize = 28f; minHeight = dp(64)
                    background = nativeRecoveryControl(base, heading, dp(16).toFloat(), dp(1), outline = style.raised)
                    id = R.id.vault_native_recovery_dice_face
                    contentDescription = resources.nativeFormat(R.string.native_recovery_dice_face, face)
                }.also(diceFaceControls::add)
                SensitiveAccessibility.protect(
                    key,
                    nodeDescription = { resources.nativeFormat(R.string.native_recovery_dice_face, face) },
                    eventDescription = {
                        resources.nativeFormat(R.string.native_recovery_dice_count,
                            session.diceCount, AndroidRecoverySession.MIN_DICE_ROLLS)
                    },
                    suppressActivationEvents = true,
                )
                row.addView(key, LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f).apply {
                    marginStart = dp(4); marginEnd = dp(4)
                })
            }
            column.addView(row, rowParams(8))
        }
        diceFinishControl = button(resources.getString(R.string.native_recovery_dice_finish), true) {
            mutate {
                diceMessage = when (session.finishDice()) {
                    AndroidRecoverySession.DiceFinish.READY -> null
                    AndroidRecoverySession.DiceFinish.TOO_FEW -> DiceMessage.TOO_FEW
                    AndroidRecoverySession.DiceFinish.BIASED -> if (session.diceCount < AndroidRecoverySession.MAX_DICE_ROLLS) {
                        DiceMessage.BIASED
                    } else {
                        DiceMessage.RESTART
                    }
                }
                if (session.phase == AndroidRecoverySession.Phase.DICE_ENTRY) {
                    updateDiceEntryState()
                } else {
                    render()
                    scroll.scrollTo(0, 0)
                    requestAccessibilityFocus(revealHeading, session.phase)
                }
            }
        }.apply { id = R.id.vault_native_recovery_dice_finish }
            .also(::pinPrimary)
        column.addView(text(
            resources.getString(R.string.native_recovery_dice_disclaimer),
            14f, regular, secondary, 16,
        ))
        updateDiceEntryState()
    }

    private fun updateDiceEntryState() {
        if (closed || session.phase != AndroidRecoverySession.Phase.DICE_ENTRY) return
        diceCountView?.text = resources.nativeFormat(
            R.string.native_recovery_dice_count,
            session.diceCount,
            AndroidRecoverySession.MIN_DICE_ROLLS,
        )
        diceMessageView?.apply {
            text = diceMessage?.let(::diceMessageText).orEmpty()
        }
        diceMessageBox?.visibility = if (diceMessage == null) View.GONE else View.VISIBLE
        val restartRequired = session.diceRestartRequired
        diceFaceControls.forEach { control ->
            control.isEnabled = !restartRequired && session.diceCount < AndroidRecoverySession.MAX_DICE_ROLLS
            control.alpha = if (control.isEnabled) 1f else 0.45f
        }
        diceUndoControl?.apply {
            isEnabled = !restartRequired && session.diceCount > 0
            alpha = if (isEnabled) 1f else 0.45f
        }
        diceFinishControl?.apply {
            isEnabled = !restartRequired && session.diceCount >= AndroidRecoverySession.MIN_DICE_ROLLS
            alpha = 1f
        }
    }

    private fun renderReveal() {
        column.setPadding(dp(16), dp(20), dp(16), dp(16))
        revealHeading = mountRecoveryBar(R.string.native_recovery_write_title, leading = true, action = ::close)
        column.addView(nativeRecoveryNotice(context, resources.getString(R.string.native_recovery_write_body),
            NativeVizorGlyph.WARNING, style.warning))
        column.addView(NativeSeedPhraseCard(activity, resources.getString(R.string.native_recovery_seed_phrase_card),
            List(24) { WordView(it, inPhraseCard = true) }), rowParams(20))
        pinPrimary(button(resources.getString(R.string.native_recovery_write_done), true) {
            mutate {
                session.beginConfirmation()
                render()
                scroll.scrollTo(0, 0)
            }
        }.apply { id = R.id.vault_native_recovery_primary; minHeight = dp(50) })
    }

    private fun renderInput() {
        val restoring = session.phase == AndroidRecoverySession.Phase.ENTERING
        if (restoring && session.selectedCount == 24 && session.editingPosition == null) {
            renderRestoreReview()
            return
        }
        val editing = restoring && session.editingPosition != null
        val inputColumn = if (restoring) {
            val header = LinearLayout(context).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(dp(16), 0, dp(16), 0)
                isSaveEnabled = false
                importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
                importantForContentCapture = IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
            }
            entryHeader = header
            addView(header, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT, Gravity.TOP))
            val title = NativeVizorTitle(context, 28f).apply {
                text = resources.getString(R.string.native_recovery_restore_wallet); typeface = style.title; setTextColor(heading)
                gravity = Gravity.START; isAccessibilityHeading = true; isSaveEnabled = false
                setPadding(dp(4), 0, dp(4), 0)
            }
            header.addView(NativeVizorHeader(context, null, makeCloseControl().also { closeControl = it }))
            column.addView(title, rowParams(0))
            header.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> updateEntryLayout() }
            selectedWords = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
            column
        } else {
            mountRecoveryBar(R.string.native_recovery_confirm_title, leading = true,
                label = R.string.native_recovery_show_words_again, action = ::showWordsAgain)
            column.addView(recoveryPrompt(R.string.native_recovery_confirm_heading))
            positionChips = NativeRecoveryPositionChips(context).also { column.addView(it, rowParams(8)) }
            column.addView(recoveryPrompt(R.string.native_recovery_confirm_saved).apply {
                setPadding(dp(38), 0, dp(38), 0)
            }, rowParams(16))
            if (session.confirmationMismatch) {
                column.addView(nativeRecoveryNotice(context,
                    resources.getString(R.string.native_recovery_confirmation_mismatch),
                    NativeVizorGlyph.WARNING, errorInk).apply {
                    accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_ASSERTIVE
                }, rowParams(12))
            }
            column
        }
        if (restoring) {
            inputTitle = text("", 15f, regular, secondary, 8).apply {
                id = R.id.vault_native_recovery_title
                accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_POLITE
                gravity = Gravity.START
            }.also { inputColumn.addView(it) }
        }
        if (restoreError) column.addView(recoveryErrorNotice(), rowParams(12))
        prefixInput = SecureRecoveryEditText(context).apply {
            id = R.id.vault_native_recovery_word_input
            keyListener = DigitsKeyListener.getInstance("abcdefghijklmnopqrstuvwxyz ")
            setSingleLine(true)
            setRawInputType(InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD or
                InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS)
            imeOptions = EditorInfo.IME_FLAG_NO_EXTRACT_UI or
                EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING or EditorInfo.IME_ACTION_NEXT
            privateImeOptions = SECRET_INPUT_PRIVATE_IME_OPTIONS
            importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
            importantForContentCapture = IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
            isSaveEnabled = false
            filters = arrayOf(RecoveryWordInputFilter(), InputFilter.LengthFilter(9))
            hint = resources.getString(R.string.native_recovery_type_word)
            textSize = 24f
            gravity = Gravity.CENTER
            typeface = style.mono
            setTextColor(heading)
            setHintTextColor(secondary)
            minimumHeight = dp(60)
            background = GradientDrawable().apply {
                setColor(base); cornerRadius = dp(14).toFloat(); setStroke(dp(2), heading)
            }
            setPadding(dp(16), dp(8), dp(16), dp(8))
            textCursorDrawable = GradientDrawable().apply { setColor(heading); setSize(dp(2), dp(32)) }
            completionWord = { runCatching { session.candidates().singleOrNull()?.let { session.dictionary[it] } }.getOrNull() }
            addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {
                    if (closed || updatingPrefixInput) return
                    val value = s?.toString().orEmpty()
                    if (value.endsWith(' ')) acceptTypedWord(value.dropLast(1))
                    else mutate { session.replacePrefix(value); refreshInput() }
                }
                override fun afterTextChanged(s: Editable?) = Unit
            })
            setOnEditorActionListener { _, actionId, _ ->
                if (actionId != EditorInfo.IME_ACTION_NEXT && actionId != EditorInfo.IME_ACTION_DONE) false
                else { acceptTypedWord(text?.toString().orEmpty()); true }
            }
            if (!restoring) {
                usesWordCard = true
                gravity = Gravity.START or Gravity.CENTER_VERTICAL
                typeface = style.title
                textSize = 28f
                background = null
                setPadding(0, dp(10), 0, dp(10))
                SensitiveAccessibility.protect(this) {
                    session.confirmationPosition()?.let { resources.nativeFormat(R.string.native_recovery_enter_word, it + 1) }
                        ?: resources.getString(R.string.native_recovery_three_words_entered)
                }
            }
            blockTextActions()
        }.also {
            prefixView = it
            if (restoring) inputColumn.addView(it, rowParams(8))
            else addWordInputCard(it, top = if (session.confirmationMismatch) 12 else 24)
            it.requestFocus()
        }
        inputError = recoveryInputError().also { inputColumn.addView(it, rowParams(8)) }
        selectedWords?.let { column.addView(it, rowParams(16)) }
        matches = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            if (restoring) setPadding(dp(8), dp(4), dp(8), dp(4))
            isSaveEnabled = false
        }
        suggestionBar = HorizontalScrollView(context).apply {
            isSaveEnabled = false
            isHorizontalScrollBarEnabled = false
            isVerticalScrollBarEnabled = false
            if (restoring) setBackgroundColor(ground)
            else {
                val font = Paint().apply {
                    typeface = medium
                    textSize = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, 16f, resources.displayMetrics)
                }
                minimumHeight = maxOf(dp(48), kotlin.math.ceil(font.fontSpacing).toInt() + dp(16))
            }
            importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
            importantForContentCapture = IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
            addView(matches, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
            addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> updateEntryLayout() }
        }.also {
            if (restoring) addView(it, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT, Gravity.BOTTOM))
            else column.addView(it, rowParams(8))
        }
        if (restoring) {
            keepCurrent = button(resources.getString(R.string.native_recovery_keep_current_word), false) {
                mutate {
                    val position = session.editingPosition ?: throw VaultFailure(VaultFailureCode.CANCELLED)
                    session.cancelEdit()
                    updatingPrefixInput = true
                    prefixInput?.setText("")
                    updatingPrefixInput = false
                    refreshInput()
                    prefixInput?.announceForAccessibility(
                        resources.nativeFormat(R.string.native_recovery_word_kept, position + 1),
                    )
                }
            }.apply {
                id = R.id.vault_native_recovery_keep_word
                background = nativeRecoveryControl(base, heading, dp(10).toFloat(), dp(2), outline = heading)
            }.also {
                it.visibility = if (editing) View.VISIBLE else View.GONE
                matches?.addView(it, LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.MATCH_PARENT))
            }
        }
        if (!restoring) {
            val control = button(resources.getString(R.string.native_recovery_confirm_backup), true) {}.apply {
                id = R.id.vault_native_recovery_primary
                minHeight = dp(50)
            }
            control.setOnClickListener {
                if (closed || primary !== control || !control.isEnabled) return@setOnClickListener
                if (session.answerCount < 3) acceptTypedWord(prefixInput?.text?.toString().orEmpty())
                if (closed || session.answerCount != 3) return@setOnClickListener
                mutate {
                    when (session.checkConfirmation()) {
                        AndroidRecoverySession.BackupCheck.MATCHED -> renderConfirmedBackup()
                        AndroidRecoverySession.BackupCheck.RETRY,
                        AndroidRecoverySession.BackupCheck.EXHAUSTED -> render()
                    }
                }
            }
            primary = control
            column.addView(control, rowParams(16))
        }
        refreshInput()
        prefixInput?.post {
            if (!closed && prefixInput?.isAttachedToWindow == true && prefixInput?.isEnabled == true) {
                activity.getSystemService(InputMethodManager::class.java)?.showSoftInput(prefixInput, InputMethodManager.SHOW_IMPLICIT)
            }
        }
    }

    private fun recoveryPrompt(label: Int) = NativeVizorText(context, 17f, 24f).apply {
        text = resources.getString(label)
        typeface = semibold
        setTextColor(heading)
        gravity = Gravity.CENTER
        isSaveEnabled = false
    }

    private fun addWordInputCard(input: EditText, top: Int) {
        wordInputCard = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(72)
            isSaveEnabled = false
            setPadding(dp(24), dp(6), dp(24), dp(6))
            background = GradientDrawable().apply { setColor(base); cornerRadius = dp(16).toFloat() }
            elevation = dp(2).toFloat()
            wordInputNumber = NativeVizorText(context, 17f, 24f).apply {
                typeface = regular
                setTextColor(secondary)
                importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
            }.also { addView(it, LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply { marginEnd = dp(16) }) }
            addView(input, LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
        }.also { column.addView(it, rowParams(top)) }
    }

    private fun renderRestoreReview() {
        val validated = session.phase == AndroidRecoverySession.Phase.RESTORE_REVIEW
        if (validated) {
            mountWalletStartHeader()
            column.addView(NativeVizorTitle(context, 28f).apply {
                text = resources.getString(R.string.native_recovery_review_title)
                typeface = style.title
                setTextColor(heading)
                isSaveEnabled = false
                isAccessibilityHeading = true
                gravity = Gravity.START
                setPadding(dp(4), 0, dp(4), 0)
                id = R.id.vault_native_recovery_title
            }, rowParams(0))
        } else {
            addTaskHeading(resources.getString(R.string.native_recovery_review_title), bodyTitle = true)
        }
        if (!restoreError) {
            column.addView(text(resources.getString(R.string.native_recovery_review_body), 15f, regular, secondary, 12))
        } else {
            column.addView(recoveryErrorNotice(), rowParams(12))
        }
        column.addView(NativeSecretWordGrid(activity, List(24) { WordView(it, editable = true) }), rowParams(16))
        primary = button(resources.getString(if (!restoreError) R.string.native_recovery_restore_wallet
            else R.string.native_recovery_fix_to_continue), true) {
                mutate {
                    try {
                        if (validated) session.resumeWalletStart() else {
                            session.beginConfirmation()
                            walletStartMode = -1
                        }
                        render()
                        scroll.scrollTo(0, 0)
                    } catch (error: VaultFailure) {
                        if (error.code == VaultFailureCode.CORRUPT &&
                            session.phase == AndroidRecoverySession.Phase.ENTERING) {
                            restoreError = true
                            render()
                        } else throw error
                    }
                }
        }.apply { id = R.id.vault_native_recovery_primary }.also {
            it.isEnabled = !restoreError
            it.alpha = 1f
            addView(it, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT, Gravity.BOTTOM).apply {
                leftMargin = dp(16); rightMargin = dp(16); bottomMargin = dp(16)
            })
            it.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> updateEntryLayout() }
            updateEntryLayout()
        }
    }

    private fun renderWalletStart() {
        mountWalletStartHeader()
        val selected = session.walletStartChoice
        if (selected is WalletStartChoice.Month) walletStartConfirmedMonth = selected
        if (walletStartMode !in 0..2) {
            walletStartMode = when (selected) {
                WalletStartChoice.None -> 0
                is WalletStartChoice.Month -> 1
                is WalletStartChoice.Height -> 2
            }
        }
        val latestMonth = session.latestWalletStartMonth()
        val monthAvailable = latestMonth >= AndroidRecoverySession.MIN_WALLET_START_MONTH
        column.addView(NativeVizorTitle(context, 28f).apply {
            text = resources.getString(R.string.native_wallet_start_title)
            typeface = style.title
            setTextColor(heading)
            isAccessibilityHeading = true
            isSaveEnabled = false
            gravity = Gravity.START
            setPadding(dp(8), 0, dp(8), 0)
            id = R.id.vault_native_recovery_title
        }, rowParams(12))
        column.addView(text(resources.getString(R.string.native_wallet_start_body), 16f, regular, secondary, 10).apply {
            setPadding(dp(8), dp(10), dp(8), 0)
        })

        val choices = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            background = surface(base)
            clipToOutline = true
        }
        choices.addView(walletStartChoiceRow(
            R.id.vault_native_wallet_start_none,
            R.string.native_wallet_start_none,
            walletStartMode == 0,
        ) {
            mutate {
                session.selectWalletStartNone()
                walletStartHeightDraft = null
                walletStartMode = 0
                renderWalletStartSelection(R.id.vault_native_wallet_start_none)
            }
        })
        choices.addView(walletStartChoiceRow(
            R.id.vault_native_wallet_start_month,
            R.string.native_wallet_start_month_year,
            walletStartMode == 1,
            enabled = monthAvailable,
        ) {
            mutate {
                val confirmed = walletStartConfirmedMonth
                val latest = session.latestWalletStartMonth()
                val confirmedMonth = confirmed?.value?.toInt()?.let {
                    runCatching { YearMonth.of(it / 100, it % 100) }.getOrNull()
                }
                if (confirmed != null && confirmedMonth != null &&
                    confirmedMonth >= AndroidRecoverySession.MIN_WALLET_START_MONTH && confirmedMonth <= latest) {
                    session.selectWalletStartMonth(confirmed.value.toInt())
                } else session.selectWalletStartNone()
                walletStartMode = 1
                renderWalletStartSelection(R.id.vault_native_wallet_start_month)
            }
        })
        choices.addView(walletStartChoiceRow(
            R.id.vault_native_wallet_start_height,
            R.string.native_wallet_start_block_height,
            walletStartMode == 2,
            divider = false,
        ) {
            walletStartMode = 2
            renderWalletStartSelection(R.id.vault_native_wallet_start_height)
        })
        column.addView(choices, rowParams(16))

        when (walletStartMode) {
            1 -> if (monthAvailable) renderWalletStartMonth(selected as? WalletStartChoice.Month)
            2 -> renderWalletStartHeight(selected as? WalletStartChoice.Height)
        }
        pinPrimary(button(resources.getString(R.string.native_wallet_start_continue), true) {
            if (!walletStartReady()) {
                primary?.let { updateProtectVaultEnabled(it, false) }
                return@button
            }
            mutate {
                session.confirmWalletStart()
                protectVault()
            }
        }.apply {
            id = R.id.vault_native_recovery_primary
            updateProtectVaultEnabled(this, walletStartReady())
        })
    }

    private fun walletStartReady(): Boolean {
        val choice = session.walletStartChoice
        return when (walletStartMode) {
            0 -> choice == WalletStartChoice.None
            1 -> choice is WalletStartChoice.Month && runCatching {
                val value = choice.value.toInt()
                val month = YearMonth.of(value / 100, value % 100)
                month >= AndroidRecoverySession.MIN_WALLET_START_MONTH &&
                    month <= session.latestWalletStartMonth()
            }.getOrDefault(false)
            2 -> choice is WalletStartChoice.Height &&
                (walletStartHeightDraft ?: choice.value.toString()).let { raw ->
                    raw.length in 1..10 && raw.all { it in '0'..'9' } &&
                        raw.toLongOrNull() == choice.value
                }
            else -> false
        }
    }

    private fun renderWalletStartSelection(selectedId: Int) {
        render()
        findViewById<View>(selectedId)?.post {
            findViewById<View>(selectedId)?.let { selected ->
                selected.requestFocus()
                selected.sendAccessibilityEvent(AccessibilityEvent.TYPE_VIEW_SELECTED)
            }
        }
    }

    private fun walletStartChoiceRow(
        id: Int,
        label: Int,
        checked: Boolean,
        divider: Boolean = true,
        enabled: Boolean = true,
        selected: () -> Unit,
    ): View = LinearLayout(context).apply {
        this.id = id
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        minimumHeight = dp(52)
        isEnabled = enabled
        isClickable = enabled
        isFocusable = enabled
        background = nativeRecoveryControl(base, heading, 0f, dp(1))
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_YES
        accessibilityDelegate = object : View.AccessibilityDelegate() {
            override fun onInitializeAccessibilityNodeInfo(
                host: View,
                info: android.view.accessibility.AccessibilityNodeInfo,
            ) {
                super.onInitializeAccessibilityNodeInfo(host, info)
                info.className = "android.widget.RadioButton"
                info.text = resources.getString(label)
                info.isCheckable = true
                info.isChecked = checked
                info.isEnabled = enabled
            }
        }
        addView(text(resources.getString(label), 16f, regular, if (enabled) heading else secondary, 0).apply {
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        },
            LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
        addView(walletStartRadio(checked), LinearLayout.LayoutParams(dp(22), dp(22)))
        setPadding(0, 0, 0, 0)
        if (enabled) setOnClickListener { selected() }
        if (divider) foreground = object : android.graphics.drawable.Drawable() {
            private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = this@AndroidRecoveryOverlay.style.raised
                strokeWidth = dp(1).toFloat()
            }
            override fun draw(canvas: Canvas) { canvas.drawLine(0f, bounds.bottom - 1f, bounds.right.toFloat(), bounds.bottom - 1f, paint) }
            override fun setAlpha(alpha: Int) { paint.alpha = alpha }
            override fun setColorFilter(filter: android.graphics.ColorFilter?) { paint.colorFilter = filter }
            @Deprecated("Deprecated in Android") override fun getOpacity() = android.graphics.PixelFormat.TRANSLUCENT
        }
    }

    private fun walletStartRadio(checked: Boolean): View = object : View(context) {
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        override fun onDraw(canvas: Canvas) {
            val center = width / 2f
            paint.style = if (checked) Paint.Style.FILL else Paint.Style.STROKE
            paint.strokeWidth = 1.5f * resources.displayMetrics.density
            paint.color = if (checked) heading else secondary
            canvas.drawCircle(center, height / 2f, minOf(width, height) / 2f - dp(1), paint)
            if (checked) {
                paint.style = Paint.Style.STROKE
                paint.strokeWidth = dp(2).toFloat()
                paint.strokeCap = Paint.Cap.ROUND
                paint.color = ground
                val path = Path().apply {
                    moveTo(width * .28f, height * .52f)
                    lineTo(width * .44f, height * .68f)
                    lineTo(width * .74f, height * .34f)
                }
                canvas.drawPath(path, paint)
            }
        }
        init { importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO }
    }

    private fun renderWalletStartMonth(selected: WalletStartChoice.Month?) {
        val latest = session.latestWalletStartMonth()
        val value = selected?.value?.toInt()?.let { YearMonth.of(it / 100, it % 100) }
        val pickerValue = value ?: latest
        val row = LinearLayout(context).apply {
            id = R.id.vault_native_wallet_start_month_picker
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(52)
            isClickable = true
            isFocusable = true
            background = nativeRecoveryControl(base, heading, dp(16).toFloat(), dp(1), outline = style.raised)
            setPadding(dp(16), 0, dp(12), 0)
            addView(text(resources.getString(R.string.native_wallet_start_month), 16f, regular, heading, 0).apply {
                maxLines = 2
            }, LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f).apply { marginEnd = dp(8) })
            addView(text(value?.let(::walletStartMonthLabel).orEmpty(), 15f, regular, secondary, 0).apply {
                maxLines = 2
                gravity = Gravity.END
            }, LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply {
                width = 0
                weight = 1f
            })
            addView(ImageView(context).apply {
                setImageResource(R.drawable.vault_icon_chevron_right)
                imageTintList = ColorStateList.valueOf(secondary)
                importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
            }, LinearLayout.LayoutParams(dp(18), dp(18)).apply { marginStart = dp(8) })
            setOnClickListener { showWalletStartMonthPicker(pickerValue, latest) }
        }
        column.addView(row, rowParams(16))
        column.addView(text(resources.getString(R.string.native_wallet_start_month_help), 14f, regular, secondary, 0).apply {
            setPadding(dp(4), 0, dp(4), 0)
        }, rowParams(8))
    }

    private fun renderWalletStartHeight(selected: WalletStartChoice.Height?) {
        walletStartHeightInput = EditText(context).apply {
            id = R.id.vault_native_wallet_start_height_input
            setSingleLine(true)
            keyListener = DigitsKeyListener.getInstance("0123456789")
            inputType = InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_VARIATION_NORMAL or
                InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            imeOptions = EditorInfo.IME_FLAG_NO_EXTRACT_UI or
                EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING or EditorInfo.IME_ACTION_DONE
            privateImeOptions = SECRET_INPUT_PRIVATE_IME_OPTIONS
            importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
            importantForContentCapture = IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
            isSaveEnabled = false
            filters = arrayOf(InputFilter { source, start, end, dest, dstart, dend ->
                val replacementIsValid = (start until end).all { source[it] in '0'..'9' }
                val resultLength = dest.length - (dend - dstart) + (end - start)
                if (replacementIsValid && resultLength <= 10) null else dest.subSequence(dstart, dend)
            }, InputFilter.LengthFilter(10))
            hint = resources.getString(R.string.native_wallet_start_block_height)
            textSize = 22f
            typeface = style.mono
            setTextColor(heading)
            setHintTextColor(secondary)
            background = nativeRecoveryControl(base, heading, dp(16).toFloat(), dp(2), outline = heading)
            setPadding(dp(16), dp(12), dp(16), dp(12))
            addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {
                    walletStartHeightDraft = s?.toString().orEmpty()
                    val valid = runCatching {
                        session.selectWalletStartHeight(s?.toString().orEmpty())
                    }.isSuccess
                    primary?.let { updateProtectVaultEnabled(it, valid) }
                }
                override fun afterTextChanged(s: Editable?) = Unit
            })
            (walletStartHeightDraft ?: selected?.value?.toString())?.let(::setText)
            setTextIsSelectable(false)
            isLongClickable = false
            setOnDragListener { _, _: DragEvent -> true }
        }
        column.addView(walletStartHeightInput, rowParams(16))
        column.addView(text(resources.getString(R.string.native_wallet_start_height_help), 14f, regular, secondary, 0).apply {
            setPadding(dp(4), 0, dp(4), 0)
        }, rowParams(8))
        walletStartHeightInput?.post {
            if (!closed && walletStartHeightInput?.isAttachedToWindow == true) {
                walletStartHeightInput?.requestFocus()
                activity.getSystemService(InputMethodManager::class.java)
                    ?.showSoftInput(walletStartHeightInput, InputMethodManager.SHOW_IMPLICIT)
            }
        }
    }

    private fun showWalletStartMonthPicker(initial: YearMonth, latest: YearMonth) {
        dismissWalletStartMonthDialog()
        var pendingYear = initial.year
        var pendingMonth = initial.monthValue
        val monthNames = DateFormatSymbols.getInstance(Locale.getDefault()).months.take(12).toTypedArray()
        val year = NumberPicker(context).apply {
            minValue = AndroidRecoverySession.MIN_WALLET_START_MONTH.year
            maxValue = latest.year
            value = pendingYear
            wrapSelectorWheel = false
            contentDescription = resources.getString(R.string.native_wallet_start_month_year)
        }
        val month = NumberPicker(context).apply {
            displayedValues = monthNames
            wrapSelectorWheel = false
            contentDescription = resources.getString(R.string.native_wallet_start_month)
        }
        fun updateBounds() {
            month.displayedValues = null
            month.minValue = if (year.value == AndroidRecoverySession.MIN_WALLET_START_MONTH.year) 10 else 1
            month.maxValue = if (year.value == latest.year) latest.monthValue else 12
            month.value = pendingMonth.coerceIn(month.minValue, month.maxValue)
            month.displayedValues = monthNames.copyOfRange(month.minValue - 1, month.maxValue)
            pendingMonth = month.value
        }
        month.minValue = 1
        month.maxValue = 12
        month.value = initial.monthValue
        updateBounds()
        year.setOnValueChangedListener { _, _, value ->
            pendingYear = value
            updateBounds()
        }
        month.setOnValueChangedListener { _, _, value -> pendingMonth = value }
        val content = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
            setPadding(dp(16), dp(16), dp(16), dp(16))
            isSaveEnabled = false
            isSaveFromParentEnabled = false
            importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
            importantForContentCapture = IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
            filterTouchesWhenObscured = true
            addView(month, LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
            addView(year, LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
        }
        val dialog = AlertDialog.Builder(ContextThemeWrapper(activity, context.theme))
            .setView(content)
            .setPositiveButton(android.R.string.ok, null)
            .setNegativeButton(android.R.string.cancel, null)
            .create()
        walletStartMonthDialog = dialog
        dialog.setOnDismissListener {
            if (walletStartMonthDialog === dialog) walletStartMonthDialog = null
        }
        dialog.setCanceledOnTouchOutside(true)
        dialog.show()
        for (which in listOf(AlertDialog.BUTTON_POSITIVE, AlertDialog.BUTTON_NEGATIVE)) {
            dialog.getButton(which).apply {
                setTextColor(heading)
                minHeight = maxOf(minHeight, dp(48))
                minWidth = maxOf(minWidth, dp(48))
            }
        }
        dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
            year.clearFocus()
            month.clearFocus()
            val candidate = runCatching { YearMonth.of(pendingYear, pendingMonth) }.getOrNull()
            val latestNow = runCatching { session.latestWalletStartMonth() }.getOrNull()
            if (candidate == null || latestNow == null ||
                candidate < AndroidRecoverySession.MIN_WALLET_START_MONTH || candidate > latestNow) {
                dismissWalletStartMonthDialog()
                render()
                return@setOnClickListener
            }
            mutate {
                val choice = WalletStartChoice.Month(pendingYear * 100L + pendingMonth)
                session.selectWalletStartMonth(choice.value.toInt())
                walletStartConfirmedMonth = choice
                dismissWalletStartMonthDialog()
                render()
            }
        }
        dialog.window?.let { window ->
            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
            window.decorView.isSaveEnabled = false
            window.decorView.importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
            window.decorView.importantForContentCapture = IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
            window.decorView.filterTouchesWhenObscured = true
            window.setBackgroundDrawable(surface(base))
            window.decorView.clipToOutline = true
        }
    }

    private fun dismissWalletStartMonthDialog() {
        walletStartMonthDialog?.let { dialog ->
            walletStartMonthDialog = null
            dialog.setOnDismissListener(null)
            dialog.dismiss()
        }
    }

    private fun walletStartMonthLabel(value: YearMonth): String =
        "${DateFormatSymbols.getInstance(Locale.getDefault()).months[value.monthValue - 1]} ${value.year}"

    private fun showRestoreReview() = mutate {
        session.showRestoreReview()
        render()
        scroll.scrollTo(0, 0)
    }

    private fun resumeWalletStart() = mutate {
        session.resumeWalletStart()
        render()
        scroll.scrollTo(0, 0)
    }

    private fun recoveryErrorNotice() = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.TOP
        isSaveEnabled = false
        accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_ASSERTIVE
        addView(nativeVizorGlyph(context, NativeVizorGlyph.WARNING, errorInk), LinearLayout.LayoutParams(dp(18), dp(18)).apply { marginEnd = dp(8); topMargin = dp(1) })
        addView(text(resources.getString(R.string.native_recovery_invalid_phrase), 14f, regular, errorInk, 0).apply { lineBoxSp = 20f }, LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
    }

    private fun recoveryInputError() = LinearLayout(context).apply {
        id = R.id.vault_native_recovery_input_error
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.TOP
        visibility = View.GONE
        isSaveEnabled = false
        addView(ImageView(context).apply {
            setImageResource(R.drawable.vault_icon_warning)
            imageTintList = ColorStateList.valueOf(errorInk)
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        }, LinearLayout.LayoutParams(dp(18), dp(18)).apply {
            topMargin = dp(2)
            marginEnd = dp(8)
        })
        addView(text(resources.getString(R.string.native_recovery_input_error), 14f, regular, errorInk, 0).apply { lineBoxSp = 20f },
            LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
    }

    private fun updateEntryLayout() {
        val params = scroll.layoutParams as LayoutParams
        val top = entryHeader?.height ?: 0
        val pinned = (0 until childCount).map { getChildAt(it) }.filterIsInstance<Button>().firstOrNull()
        val dockHeight = pinned?.let { it.height + dp(32) } ?: 0
        suggestionBar?.takeIf { it.parent === this }?.let { bar ->
            val barParams = bar.layoutParams as LayoutParams
            if (barParams.bottomMargin != dockHeight) {
                barParams.bottomMargin = dockHeight
                bar.layoutParams = barParams
            }
        }
        val bottom = dockHeight + (suggestionBar?.takeIf { it.parent === this && it.visibility != View.GONE }?.height ?: 0)
        if (params.topMargin != top || params.bottomMargin != bottom) {
            params.topMargin = top
            params.bottomMargin = bottom
            scroll.layoutParams = params
        }
    }

    private fun acceptTypedWord(word: String) {
        mutate {
            if (prefixInput?.text?.toString() != word) {
                updatingPrefixInput = true
                prefixInput?.setText(word)
                prefixInput?.setSelection(word.length)
                updatingPrefixInput = false
            }
            session.replacePrefix(word)
            val candidates = session.candidates()
            val exact = session.dictionary.indexOf(word).takeIf { it in candidates }
            val index = exact ?: candidates.singleOrNull()
            if (index == null) {
                inputError?.visibility = View.VISIBLE
                inputError?.announceForAccessibility(
                    resources.getString(R.string.native_recovery_input_error),
                )
                return@mutate
            }
            session.select(index)
            restoreError = false
            updatingPrefixInput = true
            prefixInput?.setText("")
            updatingPrefixInput = false
            refreshInput()
        }
    }

    private fun renderReadyToProtect() {
        // This phase is consumed synchronously by the single Restore wallet
        // action. Rendering it would indicate an interrupted submission.
        finish(failure(VaultFailureCode.NATIVE))
    }

    private fun showWordsAgain() {
        mutate { session.showWordsAgain(); render(); scroll.scrollTo(0, 0) }
    }

    private fun addShowWordsAgain() {
        column.addView(button(resources.getString(R.string.native_recovery_show_words_again), false) {
            showWordsAgain()
        }, rowParams(12))
    }

    private fun refreshInput() {
        if (closed) return
        inputError?.visibility = View.GONE
        val restoring = session.phase == AndroidRecoverySession.Phase.ENTERING
        if (restoring && session.selectedCount == 24 && session.editingPosition == null) {
            render()
            scroll.scrollTo(0, 0)
            return
        }
        val inputVisibility = if (!restoring && session.answerCount == 3) View.GONE else View.VISIBLE
        prefixView?.visibility = inputVisibility
        wordInputCard?.visibility = inputVisibility
        if (suggestionBar?.parent === this) suggestionBar?.visibility = inputVisibility
        updateEntryLayout()
        val nextTitle = if (restoring) {
            session.inputPosition()?.let { position ->
                if (session.editingPosition != null) {
                    resources.nativeFormat(R.string.native_recovery_replace_word, position + 1)
                } else {
                    resources.nativeFormat(
                        R.string.native_recovery_entry_progress,
                        session.selectedCount,
                        position + 1,
                    )
                }
            } ?: resources.getString(R.string.native_recovery_all_words_entered)
        } else session.confirmationPosition()?.let {
            resources.nativeFormat(R.string.native_recovery_enter_word, it + 1)
        } ?: resources.getString(R.string.native_recovery_three_words_entered)
        if (inputTitle?.text?.toString() != nextTitle) inputTitle?.text = nextTitle
        if (!restoring) {
            val positions = (0..2).mapNotNull(session::confirmationSlotPosition)
            positionChips?.update(positions, session.answerCount)
            wordInputNumber?.text = session.confirmationPosition()?.let { (it + 1).toString().padStart(2, '0') }
            primary?.let { control ->
                val next = positions.getOrNull(session.answerCount + 1)
                control.text = if (next == null) resources.getString(R.string.native_recovery_confirm_backup)
                else resources.nativeFormat(R.string.native_recovery_next_word, (next + 1).toString().padStart(2, '0'))
                val chevron = next?.let {
                    context.getDrawable(R.drawable.vault_icon_chevron_right)?.mutate()?.apply {
                        setBounds(0, 0, dp(18), dp(18))
                    }
                }
                control.setCompoundDrawablesRelative(null, null, chevron, null)
            }
        }
        prefixView?.requestLayout()
        prefixView?.invalidate()
        matches?.removeAllViews()
        if (restoring && session.editingPosition != null) keepCurrent?.let { matches?.addView(it) }
        val candidates = session.candidates().take(5)
        candidates.forEachIndexed { ordinal, index ->
            val suggestion = button(session.dictionary[index], false) {
                mutate {
                    val replaced = session.editingPosition
                    session.select(index)
                    restoreError = false
                    updatingPrefixInput = true
                    prefixInput?.setText("")
                    updatingPrefixInput = false
                    refreshInput()
                    if (replaced != null) {
                        prefixInput?.announceForAccessibility(
                            resources.nativeFormat(R.string.native_recovery_word_replaced, replaced + 1),
                        )
                    }
                }
            }.apply {
                typeface = if (restoring) style.mono else medium
                val highlighted = candidates.size == 1
                setTextColor(if (highlighted) buttonInk else heading)
                background = nativeRecoveryControl(if (highlighted) buttonFill else base,
                    if (highlighted) buttonInk else heading, dp(if (restoring) 10 else NativeUiRadii.PILL).toFloat(), dp(2))
                if (!restoring) setPadding(dp(16), dp(8), dp(16), dp(8))
                id = when (ordinal) {
                    0 -> R.id.vault_native_recovery_suggestion_0
                    1 -> R.id.vault_native_recovery_suggestion_1
                    2 -> R.id.vault_native_recovery_suggestion_2
                    3 -> R.id.vault_native_recovery_suggestion_3
                    4 -> R.id.vault_native_recovery_suggestion_4
                    else -> error("Recovery suggestions are bounded to five entries")
                }
            }
            SensitiveAccessibility.protect(suggestion) {
                resources.nativeFormat(R.string.native_recovery_word_suggestion_number, ordinal + 1)
            }
            matches?.addView(suggestion, LinearLayout.LayoutParams(
                LayoutParams.WRAP_CONTENT, LayoutParams.MATCH_PARENT,
            ).apply { marginEnd = dp(8) })
        }
        selectedWords?.removeAllViews()
        if (restoring) {
            selectedWords?.addView(NativeSecretWordGrid(activity,
                List(24) { position -> WordView(position, editable = position < session.selectedCount) }))
        }
        prefixView?.sendAccessibilityEvent(AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED)
        prefixInput?.isEnabled = if (restoring) {
            session.editingPosition != null || session.selectedCount < 24
        } else session.answerCount < 3
        val primaryEnabled = if (restoring) {
            session.readyForConfirmation
        } else session.answerCount == 3 || candidates.size == 1 ||
            session.dictionary.contains(prefixInput?.text?.toString().orEmpty())
        primary?.let {
            updateProtectVaultEnabled(it, primaryEnabled)
            it.compoundDrawablesRelative[2]?.setTint(if (primaryEnabled) buttonInk else secondary)
        }
        keepCurrent?.visibility = if (restoring && session.editingPosition != null) View.VISIBLE else View.GONE
        if ((!restoring && session.answerCount == 3) ||
            (restoring && session.selectedCount == 24 && session.editingPosition == null)) {
            prefixInput?.clearFocus()
            prefixInput?.windowToken?.let { token ->
                activity.getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(token, 0)
            }
        }
        keepRecoveryControlVisible()
    }

    private fun keepRecoveryControlVisible() {
        val target = when {
            session.phase == AndroidRecoverySession.Phase.CONFIRMING && primary?.isEnabled == true -> primary
            prefixInput?.isEnabled == true -> prefixInput
            else -> primary
        }
        target ?: return
        scroll.post {
            if (!closed && target.isAttachedToWindow) {
                target.requestRectangleOnScreen(Rect(0, -dp(16), target.width, target.height + dp(16)), false)
            }
        }
    }

    private fun retrySetup(code: VaultFailureCode, action: () -> Boolean) {
        if (closed) return
        if(code in setOf(VaultFailureCode.PASSCODE_UNAVAILABLE,VaultFailureCode.PASSCODE_DELAYED)) {
            collectPasscode(VaultFailure(code,waitMs=coordinator.creationPasscodeDelayMs())) { digits ->
                try { if(coordinator.replaceCreationPasscode(digits))action() else finish(failure(VaultFailureCode.CANCELLED)) }
                finally { digits.fill(0) }
            }
            return
        }
        setupRetryReason = code
        setupRetryAction = action
        render()
    }

    private fun collectPasscode(feedback:VaultFailure?=null,accepted:(ByteArray)->Unit) {
        if(closed||passcodeOverlay!=null)return
        releaseWalletStartInput()
        lateinit var overlay:WalletPasscodeOverlay
        overlay=WalletPasscodeOverlay(activity,WalletPasscodePurpose.SET,
            {digits,done->done(Result.success(digits.copyOf()))},
            {done->done(Result.success(Unit))},
            {result->
                if(passcodeOverlay===overlay)passcodeOverlay=null
                val digits=result.getOrNull()
                if(closed){digits?.fill(0)}
                else if(digits!=null)accepted(digits)
                else if(session.phase==AndroidRecoverySession.Phase.READY_TO_PROTECT) {
                    mutate {
                        session.returnToWalletStart()
                        render()
                        scroll.scrollTo(0, 0)
                    }
                }
                else if(session.phase==AndroidRecoverySession.Phase.COMMITTING)finish(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
            })
        passcodeOverlay=overlay
        overlay.present((parent as? ViewGroup)?:throw VaultFailure(VaultFailureCode.INACTIVE))
        feedback?.let(overlay::showFeedback)
    }
    private fun protectVault() {
        collectPasscode {digits->
            try{submission.submit(digits){finish(it)}}finally{digits.fill(0)}
            if(!closed)render()
        }
    }

    private fun renderExhaustedBackup() {
        renderStatus(resources.getString(R.string.native_recovery_backup_not_confirmed),
            resources.getString(R.string.native_recovery_confirmation_exhausted), NativeVizorGlyph.WARNING, errorInk)
        pinPrimary(button(resources.getString(R.string.native_recovery_create_new_wallet), true) {
            if (session.phase == AndroidRecoverySession.Phase.EXHAUSTED) mutate {
                session.createNewWalletAfterExhaustion()
                restoreError = false
                diceMessage = null
                render()
                scroll.scrollTo(0, 0)
            }
        }.apply { id = R.id.vault_native_recovery_primary })
    }

    private fun renderConfirmedBackup() {
        clearColumn()
        renderStatus(resources.getString(R.string.native_recovery_backup_confirmed),
            resources.getString(R.string.native_recovery_backup_confirmed_body), NativeVizorGlyph.CHECK,
            color(if (dark) "#7EC5A0" else "#007F49"))
        pinPrimary(button(resources.getString(R.string.native_recovery_save_wallet), true) {
            mutate { protectVault() }
        }.apply { id = R.id.vault_native_recovery_primary })
        addShowWordsAgain()
    }

    private fun finish(result: Result<Unit>) {
        if (closed) return
        closed = true
        passcodeOverlay?.close();passcodeOverlay=null
        val callback = completion
        completion = null
        setupRetryAction = null
        setupRetryReason = null
        // Hide secret views immediately, but retain the modal and its owner
        // until native abort and prepared-key cleanup have both completed.
        clearColumn()
        updateKeepAwake()
        submission.cancel { cleanup ->
            val returnCover = NativeEntryMotion.installFlutterReturnCover(this)
            (parent as? ViewGroup)?.removeView(this)
            hiddenSiblings.forEach { (view, previous) -> view.importantForAccessibility = previous }
            hiddenSiblings.clear()
            NativeEntryMotion.revealFlutter(returnCover)
            callback?.invoke(if (cleanup.isSuccess) result else failure(VaultFailureCode.STORAGE))
        }
    }

    private fun mutate(body: () -> Unit) {
        if (closed) return
        try { session.requireLive(); body() }
        catch (error: VaultFailure) { finish(Result.failure(error)) }
        catch (_: Exception) { finish(failure(VaultFailureCode.NATIVE)) }
    }

    private fun clearColumn() {
        NativeEntryMotion.cancel(this)
        releaseWalletStartInput()
        updatingPrefixInput = true
        prefixInput?.let { input ->
            input.text?.clear()
            input.clearFocus()
            input.windowToken?.let { activity.getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(it, 0) }
        }
        prefixInput = null
        updatingPrefixInput = false
        closeControl?.let { (it.parent as? ViewGroup)?.removeView(it) }
        closeControl = null
        primary?.let { if (it.parent === this) removeView(it) }
        entryHeader?.removeAllViews()
        entryHeader?.let(::removeView); entryHeader = null
        suggestionBar?.removeAllViews()
        suggestionBar?.let { (it.parent as? ViewGroup)?.removeView(it) }; suggestionBar = null
        (scroll.layoutParams as LayoutParams).apply { topMargin = 0; bottomMargin = 0 }
        scroll.requestLayout()
        column.removeAllViews()
        column.setPadding(dp(16), dp(20), dp(16), dp(32))
        column.gravity = Gravity.TOP
        (column.layoutParams as LayoutParams).height = LayoutParams.WRAP_CONTENT
        inputTitle = null
        inputError = null
        prefixView = null
        wordInputCard = null; wordInputNumber = null; positionChips = null
        matches = null
        selectedWords = null
        primary = null
        keepCurrent = null
        revealHeading = null
        revealRange = null
        diceCountView = null
        diceMessageView = null
        diceMessageBox = null
        diceFaceControls.clear()
        diceUndoControl = null
        diceFinishControl = null
    }

    private fun releaseWalletStartInput() {
        dismissWalletStartMonthDialog()
        walletStartHeightInput?.let { input ->
            input.clearFocus()
            input.windowToken?.let {
                activity.getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(it, 0)
            }
            (input.parent as? ViewGroup)?.removeView(input)
        }
        walletStartHeightInput = null
        imeVisible = false
    }

    private class SecureRecoveryEditText(context: Context) : EditText(context) {
        var completionWord: (() -> String?)? = null
        var usesWordCard = false
        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            if (usesWordCard) return super.onMeasure(widthMeasureSpec, heightMeasureSpec)
            val nominal = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, 24f, resources.displayMetrics)
            val available = MeasureSpec.getSize(widthMeasureSpec) - compoundPaddingLeft - compoundPaddingRight
            val hintWidth = Paint(paint).apply { textSize = nominal }.measureText(hint?.toString().orEmpty())
            val fitted = if (text.isNullOrEmpty() && available > 0 && hintWidth > available)
                nominal * available / hintWidth else nominal
            if (kotlin.math.abs(textSize - fitted) > 0.1f) setTextSize(TypedValue.COMPLEX_UNIT_PX, fitted)
            super.onMeasure(widthMeasureSpec, heightMeasureSpec)
        }
        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            val prefix = text?.toString().orEmpty()
            if (prefix.isEmpty()) return
            val complete = completionWord?.invoke() ?: return
            if (!complete.startsWith(prefix) || complete.length <= prefix.length) return
            val ghost = Paint(paint).apply { color = currentHintTextColor; if (!usesWordCard) alpha = 160 }
            val x = compoundPaddingLeft - scrollX + (layout?.getPrimaryHorizontal(prefix.length) ?: paint.measureText(prefix))
            canvas.drawText(complete, prefix.length, complete.length, x, baseline.toFloat(), ghost)
        }
        init {
            blockTextActions()
            SensitiveAccessibility.protect(this) {
                resources.getString(R.string.native_recovery_word_input)
            }
        }
        fun blockTextActions() {
            // TextView's key-listener setup enables long-click again. Apply this
            // after the field's final input configuration as well as at creation.
            setTextIsSelectable(false)
            val blocked = object : ActionMode.Callback {
                override fun onCreateActionMode(mode: ActionMode?, menu: Menu?) = false
                override fun onPrepareActionMode(mode: ActionMode?, menu: Menu?) = false
                override fun onActionItemClicked(mode: ActionMode?, item: MenuItem?) = false
                override fun onDestroyActionMode(mode: ActionMode?) = Unit
            }
            customSelectionActionModeCallback = blocked
            customInsertionActionModeCallback = blocked
            isLongClickable = false
        }
        override fun performLongClick(): Boolean = false
        override fun onDragEvent(event: DragEvent): Boolean = false
        override fun onTextContextMenuItem(id: Int): Boolean = false
    }

    private class RecoveryWordInputFilter : InputFilter {
        override fun filter(source: CharSequence, start: Int, end: Int, dest: Spanned,
                            dstart: Int, dend: Int): CharSequence? {
            val retainedLetters = dest.indices.count { position ->
                position !in dstart until dend && dest[position] in 'a'..'z'
            }
            var remainingLetters = (8 - retainedLetters).coerceAtLeast(0)
            val replacingTail = dend == dest.length
            val retainedSpace = dest.indices.any { position ->
                position !in dstart until dend && dest[position] == ' '
            }
            val accepted = StringBuilder(end - start)
            for (position in start until end) {
                val value = source[position]
                if (value in 'a'..'z' && remainingLetters > 0) {
                    accepted.append(value)
                    remainingLetters--
                } else if (value == ' ' && position == end - 1 && replacingTail && !retainedSpace &&
                    retainedLetters + accepted.count { it in 'a'..'z' } > 0) {
                    accepted.append(value)
                }
            }
            return if (accepted.length == end - start) null else accepted.toString()
        }
    }

    private fun addTaskHeading(value: String, bodyTitle: Boolean = false): TextView {
        val label = if (bodyTitle) NativeVizorTitle(context, 28f).apply {
            text = value; typeface = style.title; setTextColor(heading)
            isSaveEnabled = false; isAccessibilityHeading = true; gravity = Gravity.START
            setPadding(dp(4), 0, dp(4), 0)
        } else heading(value)
        label.id = R.id.vault_native_recovery_title
        // Keep cancellation reachable while large text and the IME share a short screen.
        // The public title scrolls with the form instead of consuming its viewport.
        if (bodyTitle || resources.configuration.fontScale >= 1.3f) {
            mountHeader(null)
            column.addView(label, rowParams(0))
        } else mountHeader(label)
        return label
    }

    private fun mountHeader(title: View?) {
        val close = makeCloseControl().also { closeControl = it }
        entryHeader = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(16), 0, dp(16), 0)
            addView(NativeVizorHeader(context, title, close))
            addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> updateEntryLayout() }
        }.also { addView(it, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT, Gravity.TOP)) }
    }

    private fun mountRecoveryBar(title: Int, leading: Boolean, label: Int = R.string.native_cancel,
                                 action: () -> Unit): TextView {
        val control = nativeSecretWordClose(activity, resources.getString(label), ground, heading) {
            if (!closed) action()
        }.apply {
            id = R.id.vault_native_recovery_close
            if (leading) setImageResource(R.drawable.vault_icon_back)
        }
        closeControl = control
        val bar = NativeRecoveryTitleBar(context, resources.getString(title), control, leading)
        bar.title.id = R.id.vault_native_recovery_title
        entryHeader = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            addView(bar)
            addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> updateEntryLayout() }
        }.also { addView(it, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT, Gravity.TOP)) }
        return bar.title
    }

    private fun mountWalletStartHeader() {
        val back = nativeSecretWordClose(
            activity,
            resources.getString(R.string.native_wallet_back),
            ground,
            heading,
        ) {
            if (session.phase == AndroidRecoverySession.Phase.WALLET_START) showRestoreReview()
            else if (session.phase == AndroidRecoverySession.Phase.RESTORE_REVIEW) resumeWalletStart()
        }.apply {
            id = R.id.vault_native_recovery_close
            setImageResource(R.drawable.vault_icon_back)
        }
        closeControl = back
        val label = NativeVizorText(context, 15f, 20f).apply {
            text = resources.getString(R.string.native_recovery_restore_wallet)
            typeface = medium
            setTextColor(secondary)
            gravity = Gravity.CENTER
        }
        val header = NativeVizorHeader(context, label, back)
        (back.layoutParams as LayoutParams).apply {
            gravity = Gravity.START or Gravity.CENTER_VERTICAL
            back.layoutParams = this
        }
        header.addView(nativeSecretWordClose(
            activity,
            resources.getString(R.string.native_cancel),
            ground,
            heading,
        ) { close() }.apply {
            id = R.id.vault_native_recovery_cancel
        }, FrameLayout.LayoutParams(dp(44), dp(44), Gravity.END or Gravity.CENTER_VERTICAL))
        entryHeader = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(16), 0, dp(16), 0)
            addView(header)
            addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> updateEntryLayout() }
        }.also { addView(it, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT, Gravity.TOP)) }
    }

    private fun pinPrimary(control: Button) {
        primary = control
        addView(control, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT, Gravity.BOTTOM).apply {
            setMargins(dp(16), dp(16), dp(16), dp(16))
        })
        control.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> updateEntryLayout() }
    }

    private fun renderStatus(title: String, message: String?, glyph: NativeVizorGlyph, ink: Int) {
        mountHeader(null)
        column.gravity = Gravity.CENTER
        (column.layoutParams as LayoutParams).height = LayoutParams.MATCH_PARENT
        column.addView(nativeVizorGlyph(context, glyph, ink, circled = true),
            LinearLayout.LayoutParams(dp(64), dp(64)).apply { gravity = Gravity.CENTER_HORIZONTAL })
        column.addView(NativeVizorTitle(context, 28f, NativeVizorTitleRole.STATUS).apply {
            text = title; typeface = style.title; setTextColor(heading); gravity = Gravity.CENTER
            isAccessibilityHeading = true; isSaveEnabled = false
            id = R.id.vault_native_recovery_title
        }, rowParams(20))
        message?.let {
            column.addView(text(it, 16f, regular, body, 0).apply {
                gravity = Gravity.CENTER; accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_POLITE
            }, rowParams(12))
        }
    }

    private fun makeCloseControl(): ImageButton = nativeSecretWordClose(
        activity,
        resources.getString(R.string.native_cancel),
        ground,
        heading,
    ) {
        if (!closed) close()
    }.apply { id = R.id.vault_native_recovery_close }

    private inner class WordView(private val position: Int, editable: Boolean = false, inPhraseCard: Boolean = false) :
        NativeSecretWordCell(activity, position, if (inPhraseCard) medium else style.mono, base,
            if (inPhraseCard) style.phraseWord else heading, if (inPhraseCard) style.phraseNumber else secondary,
            inPhraseCard) {
        init {
            if (session.phase == AndroidRecoverySession.Phase.ENTERING && session.inputPosition() == position) {
                foreground = GradientDrawable().apply { setColor(android.graphics.Color.TRANSPARENT); cornerRadius = dp(if (editable) 10 else NativeUiRadii.SURFACE).toFloat(); setStroke(dp(2), heading) }
            }
            if (editable) {
                isClickable = true
                background = nativeRecoveryControl(base, heading, dp(10).toFloat(), dp(2))
                setOnClickListener {
                    mutate {
                        session.beginEdit(position)
                        walletStartMode = -1
                        walletStartConfirmedMonth = null
                        walletStartHeightDraft = null
                        updatingPrefixInput = true
                        prefixInput?.setText("")
                        updatingPrefixInput = false
                        render()
                        prefixInput?.requestFocus()
                        requestAccessibilityFocus(prefixView, AndroidRecoverySession.Phase.ENTERING)
                    }
                }
            }
        }
        override fun word(): String? = runCatching { session.wordIndex(position) }.getOrNull()?.let { session.dictionary[it] }
        override fun wordLabel(): String = resources.nativeFormat(
            if (session.phase == AndroidRecoverySession.Phase.DICE_BASE) {
                R.string.native_recovery_starting_word_number
            } else {
                R.string.native_recovery_word_number
            },
            position + 1,
        )
    }


    private fun text(value: String, size: Float, face: Typeface, ink: Int, top: Int) = NativeVizorText(context, if (size == 16f) 15f else size, if (size == 14f) 21f else if (size == 16f || size == 15f) 22f else size + 4f).apply {
        text = value
        typeface = face
        setTextColor(ink)
        setPadding(0, dp(top), 0, 0)
        isSaveEnabled = false
        setTextIsSelectable(false)
    }

    private fun heading(value: String) = NativeVizorTitle(context, 24f).apply {
        text = value
        typeface = style.title
        setTextColor(heading)
        isSaveEnabled = false
        isAccessibilityHeading = true
        gravity = Gravity.CENTER
    }

    private fun button(label: String, filled: Boolean, action: () -> Unit) = Button(context).apply {
        text = label
        textSize = 16f
        typeface = medium
        isAllCaps = false
        if (filled) setTextColor(nativeVizorPrimaryText(context)) else setTextColor(heading)
        backgroundTintList = null
        background = if (filled) nativeVizorPrimaryBackground(context) else nativeRecoveryControl(ground, heading, dp(NativeUiRadii.PILL).toFloat(), dp(2))
        stateListAnimator = null; elevation = 0f; translationZ = 0f
        minHeight = dp(if (filled) 56 else 48)
        minimumWidth = 0
        gravity = Gravity.CENTER
        setPadding(dp(12), dp(12), dp(12), dp(12))
        isSaveEnabled = false
        filterTouchesWhenObscured = true
        setOnClickListener { if (!closed) action() }
    }

    private fun diceMessageText(message: DiceMessage): String = when (message) {
        DiceMessage.TOO_FEW -> resources.nativeFormat(
            R.string.native_recovery_dice_too_few,
            AndroidRecoverySession.MIN_DICE_ROLLS,
        )
        DiceMessage.BIASED -> resources.getString(R.string.native_recovery_dice_biased)
        DiceMessage.RESTART -> resources.getString(R.string.native_recovery_dice_restart)
    }

    private fun updateProtectVaultEnabled(button: Button, enabled: Boolean) {
        button.isEnabled = enabled
        button.alpha = 1f
        val fill = if (enabled) buttonFill else disabledFill
        val ink = if (enabled) buttonInk else secondary
        button.setTextColor(ink)
        button.background = nativeRecoveryControl(fill, ink, dp(NativeUiRadii.PILL).toFloat(), dp(2))
    }

    private fun rowParams(top: Int) = LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply {
        topMargin = dp(top)
    }
    private fun requestAccessibilityFocus(
        target: View?,
        expectedPhase: AndroidRecoverySession.Phase,
        announcement: String? = null,
    ) {
        target ?: return
        target.post {
            if (!NativeRecoveryAccessibility.canMoveFocus(closed, session.phase, expectedPhase,
                    isAttachedToWindow,
                    windowVisibility == View.VISIBLE, hasWindowFocus(),
                    target.isAttachedToWindow, target.isShown)) return@post
            target.performAccessibilityAction(AccessibilityNodeInfo.ACTION_ACCESSIBILITY_FOCUS, null)
            announcement?.let(target::announceForAccessibility)
        }
    }
    private fun surface(ink: Int) = GradientDrawable().apply { setColor(ink); cornerRadius = dp(NativeUiRadii.SURFACE).toFloat() }
    private fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()
    private fun sp(value: Float) = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, value, resources.displayMetrics)
    private fun color(value: String) = android.graphics.Color.parseColor(value)
    private fun failure(code: VaultFailureCode): Result<Unit> = Result.failure(VaultFailure(code))
}

internal object NativeRecoveryAccessibility {
    fun canMoveFocus(closed: Boolean, phase: AndroidRecoverySession.Phase,
                     expectedPhase: AndroidRecoverySession.Phase,
                     overlayAttached: Boolean,
                     windowVisible: Boolean, hasWindowFocus: Boolean, targetAttached: Boolean,
                     targetShown: Boolean): Boolean =
        !closed && phase == expectedPhase && overlayAttached &&
            windowVisible && hasWindowFocus && targetAttached && targetShown
}

// Draw bounded dictionary glyph ranges without retaining a word layout or
// creating a text-input/selection/state-restoration surface.
internal object NativeRecoveryWordLayout {
    fun lineCount(paint: Paint, word: String, width: Float): Int {
        var start = 0
        var lines = 0
        while (start < word.length) {
            start += paint.breakText(word, start, word.length, true, maxOf(1f, width), null).coerceAtLeast(1)
            lines++
        }
        return maxOf(1, lines)
    }

    fun draw(canvas: Canvas, paint: Paint, word: String, x: Float, baseline: Float, width: Float) {
        var start = 0
        var y = baseline
        while (start < word.length) {
            val end = start + paint.breakText(word, start, word.length, true, maxOf(1f, width), null).coerceAtLeast(1)
            canvas.drawText(word, start, end, x, y, paint)
            start = end
            y += paint.fontSpacing
        }
    }
}

internal fun nativeRecoveryControl(fill: Int, ink: Int, radius: Float, focusWidth: Int,
                                   outline: Int? = null): RippleDrawable {
    fun surface(focused: Boolean) = GradientDrawable().apply {
        setColor(fill); cornerRadius = radius
        if (focused || outline != null) setStroke(if (focused) focusWidth else maxOf(1, focusWidth / 2), outline ?: ink)
    }
    val states = StateListDrawable().apply {
        addState(intArrayOf(android.R.attr.state_enabled, android.R.attr.state_focused), surface(true))
        addState(intArrayOf(), surface(false))
    }
    val mask = GradientDrawable().apply { setColor(android.graphics.Color.WHITE); cornerRadius = radius }
    return RippleDrawable(ColorStateList.valueOf((ink and 0x00ffffff) or 0x33000000), states, mask)
}
