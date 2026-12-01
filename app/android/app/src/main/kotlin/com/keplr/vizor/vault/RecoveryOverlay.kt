package com.keplr.vizor.vault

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
import android.text.SpannableString
import android.text.Spanned
import android.text.TextWatcher
import android.text.method.DigitsKeyListener
import android.text.style.AbsoluteSizeSpan
import android.text.style.TypefaceSpan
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
    private val newSession: () -> AndroidRecoverySession,
    private val profile: AndroidVaultProfile,
    private val coordinator: AndroidVaultCoordinator,
    private val idle: AndroidIdlePreferenceController? = null,
    private val pinFirst: Boolean,
    private var completion: ((Result<Unit>) -> Unit)?,
) : FrameLayout(AppAppearance.themedContext(activity)), AutoCloseable {
    constructor(
        activity: Activity,
        session: AndroidRecoverySession,
        profile: AndroidVaultProfile,
        coordinator: AndroidVaultCoordinator,
        idle: AndroidIdlePreferenceController? = null,
        completion: (Result<Unit>) -> Unit,
    ) : this(activity, { session }, profile, coordinator, idle, false, completion)

    private var recoverySession: AndroidRecoverySession? = null
    private val session get() = checkNotNull(recoverySession)
    private var setupAuthorization: ByteArray? = null
    private var cancelSetupCheck: (() -> Unit)? = null
    private var setupCheckPending = false
    private var retirementAfterCheck: (() -> Unit)? = null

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
    private val scroll = NativeEdgeFadeScrollView(context)
    private val content = FrameLayout(context)
    private val column = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
    private var closeControl: View? = null
    private var closed = false
    private var setupWordsRevealed = false
    private var passcodeOverlay:WalletPasscodeOverlay?=null
    private val submission by lazy { AndroidRecoverySubmission(session, profile, coordinator, ::retrySetup) }
    private var editWordTitle: TextView? = null
    private var restoreProgress: NativeSetupProgress? = null
    private var wordInputNumber: TextView? = null
    private var wordInputCard: LinearLayout? = null
    private var inputError: View? = null
    private var prefixView: View? = null
    private var prefixInput: EditText? = null
    private var updatingPrefixInput = false
    private var matches: LinearLayout? = null
    private var entryHeader: LinearLayout? = null
    private var suggestionBar: HorizontalScrollView? = null
    private var primary: Button? = null
    private var setupRetryAction: (() -> Boolean)? = null
    private var setupRetryReason: VaultFailureCode? = null
    private var restoreError = false
    private var walletStartHeightInput: EditText? = null
    private var walletStartHeightDraft: String? = null
    private var walletStartMode = -1
    private var walletStartConfirmedMonth: WalletStartChoice.Month? = null
    private var walletStartMonthDialog: Dialog? = null
    private var imeVisible = false
    private var revealHeading: TextView? = null
    private var revealPage = 0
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
        if (!pinFirst) {
            recoverySession = newSession()
            render()
        }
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
        if (pinFirst) presentSetupPIN(parent)
        else if (session.phase == AndroidRecoverySession.Phase.REVEALING) {
            requestAccessibilityFocus(revealHeading, session.phase)
        }
    }

    override fun close() = finish(failure(if (recoverySession?.phase == AndroidRecoverySession.Phase.EXHAUSTED)
        VaultFailureCode.BACKUP_EXHAUSTED else VaultFailureCode.CANCELLED))

    fun handleBack(): Boolean {
        if (closed) return false
        passcodeOverlay?.let { return it.handleBack() }
        if (imeVisible) {
            walletStartHeightInput?.windowToken?.let {
                activity.getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(it, 0)
            }
            imeVisible = false
            return true
        }
        when (recoverySession?.phase) {
            AndroidRecoverySession.Phase.WALLET_START -> showRestoreReview()
            AndroidRecoverySession.Phase.RESTORE_REVIEW -> resumeWalletStart()
            else -> close()
        }
        return true
    }

    fun interrupt() = finish(failure(if (recoverySession?.phase == AndroidRecoverySession.Phase.COMMITTING)
        VaultFailureCode.INACTIVE else VaultFailureCode.RECOVERY_INTERRUPTED))

    private fun updateKeepAwake() {
        val secretVisible = !closed && parent != null && recoverySession?.phase in setOf(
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
            AndroidRecoverySession.Phase.REVEALING -> renderReveal()
            AndroidRecoverySession.Phase.ENTERING -> renderInput()
            AndroidRecoverySession.Phase.CONFIRMING ->
                if (session.quizVerified) renderConfirmedBackup() else renderQuiz()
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

    private fun renderReveal() {
        column.setPadding(dp(16), dp(20), dp(16), dp(16))
        mountBackupProgressBar(0.08f)
        val intro = NativeSeedPhraseIntroduction(context, setup = true)
        revealHeading = intro.title
        intro.title.id = R.id.vault_native_recovery_title
        column.addView(intro, rowParams(24))
        val revealed = setupWordsRevealed
        val cells = List(24) { position ->
            if (revealed) WordView(position, inPhraseCard = true, readOnlyPhrase = true)
            else NativeVizorText(context, VaultFoundationTokens.callout).apply {
                text = "••••"
                gravity = Gravity.CENTER
                setTextColor(style.phraseWord)
                importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
            }
        }
        column.addView(NativeSeedPhraseCard(activity, null, cells,
            readOnlyPhrase = true), rowParams(8))
        column.addView(NativeDashedNotice(context), rowParams(16))
        val actionId = if (revealed) R.id.vault_native_recovery_primary else R.id.vault_native_recovery_show_words
        val label = if (revealed) R.string.native_recovery_write_done else R.string.native_recovery_setup_show_words
        pinPrimary(button(resources.getString(label), true) {
            if (setupWordsRevealed != revealed || session.phase != AndroidRecoverySession.Phase.REVEALING)
                return@button
            mutate {
                if (revealed) {
                    session.startQuiz()
                    setupWordsRevealed = false
                } else {
                    setupWordsRevealed = true
                }
                render()
                scroll.scrollTo(0, 0)
            }
        }.apply { id = actionId })
    }

    private fun renderQuiz() {
        val index = session.quizIndex ?: return
        mountBackupProgressBar(NativeSetupProgress.backupFraction(index))
        column.addView(NativeVizorText(context, VaultFoundationTokens.title, wholeWordFloorSp = 16f).apply {
            text = resources.nativeFormat(R.string.native_recovery_quiz_select, index + 1)
            gravity = Gravity.CENTER
            isSaveEnabled = false
            isAccessibilityHeading = true
            setTextColor(heading)
        }, rowParams(16))
        column.addView(NativeVizorText(context, VaultFoundationTokens.body).apply {
            text = resources.getString(R.string.native_recovery_quiz_instructions)
            gravity = Gravity.CENTER
            isSaveEnabled = false
            setTextColor(secondary)
        }, rowParams(10))
        val generation = session.quizGeneration
        for (position in 0..4) {
            val word = checkNotNull(session.quizOption(position))
            val choice = button(word, false) {
                if (session.quizGeneration != generation) return@button
                mutate {
                    session.chooseQuiz(generation, position)
                    render()
                    scroll.scrollTo(0, 0)
                }
            }.apply {
                tag = "backup-option-" + (position + 1)
                minHeight = dp(58)
                textSize = 19f
                typeface = VaultFoundationTokens.headline.typeface()
                gravity = Gravity.START or Gravity.CENTER_VERTICAL
                setPadding(dp(16), dp(12), dp(16), dp(12))
                background = nativeRecoveryControl(base, heading, dp(18).toFloat(), dp(2))
                val chevron = context.getDrawable(R.drawable.vault_icon_chevron_right)?.mutate()?.apply {
                    setBounds(0, 0, dp(22), dp(22))
                    setTint(secondary)
                }
                setCompoundDrawablesRelative(null, null, chevron, null)
                isSaveEnabled = false
                isSaveFromParentEnabled = false
                importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
                importantForContentCapture = IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
                SensitiveAccessibility.protect(this) {
                    resources.nativeFormat(R.string.native_recovery_quiz_option, position + 1)
                }
            }
            column.addView(choice, rowParams(if (position == 0) 44 else 8))
        }
        val tries = NativeVizorText(context, VaultFoundationTokens.headline).apply {
            text = if (session.quizTriesLeft == 1)
                resources.getString(R.string.native_recovery_quiz_one_try)
            else resources.nativeFormat(R.string.native_recovery_quiz_tries, session.quizTriesLeft)
            gravity = Gravity.CENTER
            isSaveEnabled = false
            setTextColor(if (session.quizWrong) style.warning else secondary)
        }
        column.addView(tries, rowParams(16))
        if (session.quizWrong) tries.announceForAccessibility(tries.text)
    }

    private fun renderInput() {
        if (session.selectedCount == 24 && session.editingPosition == null) {
            renderRestoreReview()
            return
        }
        val editing = session.editingPosition != null
        restoreProgress = mountBackupProgressBar(NativeSetupProgress.backupFraction(session.selectedCount))
        column.addView(NativeVizorText(context, VaultFoundationTokens.title, wholeWordFloorSp = 16f).apply {
            id = R.id.vault_native_recovery_title
            setText(R.string.native_recovery_restore_phrase_title)
            setTextColor(heading)
            gravity = Gravity.CENTER
            isAccessibilityHeading = true
        }, rowParams(20))
        column.addView(NativeVizorText(context, VaultFoundationTokens.body).apply {
            setText(R.string.native_recovery_restore_phrase_instruction)
            setTextColor(body)
            gravity = Gravity.CENTER
        }, rowParams(12))
        session.editingPosition?.let { position ->
            editWordTitle = NativeVizorText(context, VaultFoundationTokens.headline).apply {
                setTextColor(heading)
                gravity = Gravity.CENTER
                accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_POLITE
                isSaveEnabled = false
            }.also { column.addView(it, rowParams(12)) }
            column.addView(NativeVizorText(context, VaultFoundationTokens.callout).apply {
                text = resources.nativeFormat(R.string.native_recovery_replace_word_hint, position + 1)
                setTextColor(secondary)
                gravity = Gravity.CENTER
                isSaveEnabled = false
            }, rowParams(4))
        }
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
            hint = SpannableString(resources.getString(R.string.native_recovery_type_word)).apply {
                val readingPx = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, 16f, resources.displayMetrics)
                setSpan(AbsoluteSizeSpan(kotlin.math.round(readingPx).toInt()), 0, length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                setSpan(TypefaceSpan(regular), 0, length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            }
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
            usesWordCard = true
            gravity = Gravity.START or Gravity.CENTER_VERTICAL
            val restoreRole = VaultFoundationTokens.title2
            typeface = restoreRole.typeface()
            fontFeatureSettings = "lnum"
            textSize = restoreRole.sizeSp
            background = null
            setPadding(0, dp(10), 0, dp(10))
            SensitiveAccessibility.protect(this) {
                resources.getString(R.string.native_recovery_word_input)
            }
            blockTextActions()
        }.also {
            prefixView = it
            addWordInputCard(it)
            it.requestFocus()
        }
        inputError = recoveryInputError().also { column.addView(it, rowParams(8)) }
        matches = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            isSaveEnabled = false
        }
        suggestionBar = HorizontalScrollView(context).apply {
            isSaveEnabled = false
            isHorizontalScrollBarEnabled = false
            isVerticalScrollBarEnabled = false
            val font = Paint().apply {
                typeface = medium
                textSize = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, 16f, resources.displayMetrics)
            }
            minimumHeight = maxOf(dp(48), kotlin.math.ceil(font.fontSpacing).toInt() + dp(16))
            importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
            importantForContentCapture = IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
            addView(matches, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
        }.also { column.addView(it, rowParams(8)) }
        if (editing) {
            val keep = button(resources.getString(R.string.native_recovery_keep_current_word), false) {
                mutate {
                    val position = session.editingPosition ?: throw VaultFailure(VaultFailureCode.CANCELLED)
                    session.cancelEdit()
                    refreshInput()
                    primary?.announceForAccessibility(
                        resources.nativeFormat(R.string.native_recovery_word_kept, position + 1),
                    )
                }
            }.apply {
                id = R.id.vault_native_recovery_keep_word
                minHeight = dp(50)
                background = nativeRecoveryControl(base, heading, dp(NativeUiRadii.PILL).toFloat(),
                    dp(2), outline = style.controlOutline, outlineWidth = kotlin.math.round(1.5f * resources.displayMetrics.density).toInt())
            }
            column.addView(keep, rowParams(16))
        } else {
            val next = button(resources.getString(R.string.native_wallet_start_continue), true) {
                acceptTypedWord(prefixInput?.text?.toString().orEmpty())
            }.apply {
                id = R.id.vault_native_recovery_primary
                minHeight = dp(50)
            }
            primary = next
            column.addView(next, rowParams(16))
        }
        refreshInput()
        prefixInput?.post {
            if (!closed && prefixInput?.isAttachedToWindow == true && prefixInput?.isEnabled == true) {
                activity.getSystemService(InputMethodManager::class.java)?.showSoftInput(prefixInput, InputMethodManager.SHOW_IMPLICIT)
            }
        }
    }

    private fun addWordInputCard(input: EditText) {
        wordInputCard = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(72)
            isSaveEnabled = false
            setPadding(dp(24), dp(6), dp(24), dp(6))
            background = GradientDrawable().apply {
                setColor(if (AppAppearance.isDark(context))
                    VaultFoundationTokens.Dark.surface else VaultFoundationTokens.Light.canvas)
                cornerRadius = VaultFoundationTokens.cardRadius * resources.displayMetrics.density
                setStroke(dp(1), style.controlOutline)
            }
            wordInputNumber = NativeVizorText(context, VaultFoundationTokens.headline).apply {
                setTextColor(secondary)
                importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
            }.also { addView(it, LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply { marginEnd = dp(16) }) }
            addView(input, LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
        }.also { column.addView(it, rowParams(20)) }
    }

    private fun renderRestoreReview() {
        val validated = session.phase == AndroidRecoverySession.Phase.RESTORE_REVIEW
        mountRecoveryBar(R.string.native_recovery_restore_wallet, leading = false,
            controlId = if (validated) R.id.vault_native_recovery_cancel else R.id.vault_native_recovery_close,
            action = ::close)
        if (!restoreError) {
            column.addView(NativeVizorText(context, VaultFoundationTokens.body).apply {
                text = resources.getString(R.string.native_recovery_review_body)
                setTextColor(body)
                isSaveEnabled = false
            })
        } else {
            column.addView(nativeRecoveryNotice(context,
                resources.getString(R.string.native_recovery_invalid_phrase),
                NativeVizorGlyph.WARNING, errorInk).apply {
                accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_ASSERTIVE
            })
        }
        column.addView(NativeSeedPhraseCard(context,
            resources.getString(R.string.native_recovery_review_title),
            List(24) { WordView(it, editable = true, inPhraseCard = true) }, editableReview = true), rowParams(16))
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
        column.addView(NativeVizorText(context, VaultFoundationTokens.title, wholeWordFloorSp = 16f).apply {
            text = resources.getString(R.string.native_wallet_start_title)
            setTextColor(heading)
            isAccessibilityHeading = true
            isSaveEnabled = false
            gravity = Gravity.CENTER
            setPadding(dp(8), 0, dp(8), 0)
            id = R.id.vault_native_recovery_title
        }, rowParams(12))
        column.addView(NativeVizorText(context, VaultFoundationTokens.body).apply {
            text = resources.getString(R.string.native_wallet_start_body)
            setTextColor(secondary)
            gravity = Gravity.CENTER
            isSaveEnabled = false
            setPadding(dp(8), 0, dp(8), 0)
        }, rowParams(10))

        val choices = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            background = GradientDrawable().apply {
                setColor(base)
                cornerRadius = VaultFoundationTokens.cardRadius * resources.displayMetrics.density
            }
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
        addView(NativeVizorText(context, VaultFoundationTokens.body).apply {
            text = resources.getString(label)
            setTextColor(if (enabled) heading else secondary)
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
            isSaveEnabled = false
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
            addView(text(resources.getString(R.string.native_wallet_start_month), 16f, regular, heading, 0),
                LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f).apply { marginEnd = dp(8) })
            addView(text(value?.let(::walletStartMonthLabel).orEmpty(), 16f, regular, secondary, 0).apply {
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
        column.addView(text(resources.getString(R.string.native_wallet_start_month_help), 16f, regular, secondary, 0).apply {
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
        column.addView(text(resources.getString(R.string.native_wallet_start_height_help), 16f, regular, secondary, 0).apply {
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
        addView(NativeVizorText(context, 16f, 24f).apply {
            text = resources.getString(R.string.native_recovery_input_error)
            typeface = regular
            setTextColor(errorInk)
        }, LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
    }

    private fun updateEntryLayout() {
        val params = scroll.layoutParams as LayoutParams
        val top = entryHeader?.height ?: 0
        val pinned = (0 until childCount).map { getChildAt(it) }.filterIsInstance<Button>().firstOrNull()
        val dockHeight = pinned?.let { it.height + dp(32) } ?: 0
        val bottom = dockHeight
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
                if (session.phase == AndroidRecoverySession.Phase.ENTERING) {
                    suggestionBar?.visibility = View.GONE
                    primary?.let { updateProtectVaultEnabled(it, false) }
                }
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

    private fun refreshInput() {
        if (closed) return
        inputError?.visibility = View.GONE
        if (session.selectedCount == 24 && session.editingPosition == null) {
            render()
            scroll.scrollTo(0, 0)
            return
        }
        updateEntryLayout()
        val position = checkNotNull(session.inputPosition())
        val editing = session.editingPosition != null
        wordInputNumber?.text = (position + 1).toString().padStart(2, '0')
        if (editing) editWordTitle?.text = resources.nativeFormat(R.string.native_recovery_replace_word, position + 1)
        restoreProgress?.update(NativeSetupProgress.backupFraction(session.selectedCount),
            resources.nativeFormat(R.string.native_recovery_entry_progress, session.selectedCount, position + 1))
        prefixView?.requestLayout()
        prefixView?.invalidate()
        matches?.removeAllViews()
        val candidates = session.candidates().take(5)
        if (candidates.isNotEmpty()) suggestionBar?.visibility = View.VISIBLE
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
                        primary?.announceForAccessibility(
                            resources.nativeFormat(R.string.native_recovery_word_replaced, replaced + 1),
                        )
                    }
                }
            }.apply {
                typeface = medium
                val highlighted = candidates.size == 1
                setTextColor(if (highlighted) buttonInk else heading)
                background = nativeRecoveryControl(if (highlighted) buttonFill else base,
                    if (highlighted) buttonInk else heading, dp(NativeUiRadii.PILL).toFloat(), dp(2))
                setPadding(dp(16), dp(8), dp(16), dp(8))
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
        prefixView?.sendAccessibilityEvent(AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED)
        val primaryEnabled = candidates.size == 1 ||
            session.dictionary.contains(prefixInput?.text?.toString().orEmpty())
        primary?.let {
            updateProtectVaultEnabled(it, primaryEnabled)
            it.compoundDrawablesRelative[2]?.setTint(if (primaryEnabled) buttonInk else secondary)
        }
        keepRecoveryControlVisible()
    }

    private fun keepRecoveryControlVisible() {
        val target = when {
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
    private fun presentSetupPIN(parent: ViewGroup) {
        val pad = WalletPasscodeOverlay(
            activity, WalletPasscodePurpose.SET,
            { digits, reply ->
                setupCheckPending = true
                cancelSetupCheck = coordinator.checkRecoveryPIN(profile, digits) { result ->
                    setupCheckPending = false
                    cancelSetupCheck = null
                    setupAuthorization = result.getOrNull()
                    if (closed) {
                        retirementAfterCheck?.invoke()
                    } else {
                        reply(result.map { ByteArray(0) })
                    }
                }.takeIf { setupCheckPending }
            },
            { done -> done(Result.success(Unit)) },
            { result ->
                passcodeOverlay = null
                if (!closed) {
                    if (result.isSuccess && setupAuthorization != null) {
                        try {
                            recoverySession = newSession()
                            render()
                            if (session.phase == AndroidRecoverySession.Phase.REVEALING) {
                                requestAccessibilityFocus(revealHeading, session.phase)
                            }
                        } catch (error: Exception) { finish(Result.failure(error)) }
                    } else {
                        finish(Result.failure(result.exceptionOrNull() ?: VaultFailure(VaultFailureCode.STORAGE)))
                    }
                }
            },
            showsSetupProgress = true,
        )
        passcodeOverlay = pad
        pad.present(parent)
    }

    private fun protectVault() {
        if (pinFirst) {
            val authorization = setupAuthorization ?: throw VaultFailure(VaultFailureCode.CANCELLED)
            submission.submit(ByteArray(0), authorization) { finish(it) }
            if (!closed) render()
            return
        }
        collectPasscode {digits->
            try{submission.submit(digits){finish(it)}}finally{digits.fill(0)}
            if(!closed)render()
        }
    }

    private fun renderExhaustedBackup() {
        renderStatus(resources.getString(R.string.native_recovery_quiz_check_paper),
            resources.getString(R.string.native_recovery_quiz_check_paper_body), NativeVizorGlyph.PRIORITY_HIGH,
            style.warning, backupPresentation = true, backupProgress = 0.08f)
        pinPrimary(button(resources.getString(R.string.native_recovery_quiz_show_words), true) {
            if (session.phase == AndroidRecoverySession.Phase.EXHAUSTED) mutate {
                session.returnToQuizWords()
                setupWordsRevealed = true
                restoreError = false
                render()
                scroll.scrollTo(0, 0)
            }
        }.apply { id = R.id.vault_native_recovery_primary })
    }

    private fun renderConfirmedBackup() {
        clearColumn()
        renderStatus(resources.getString(R.string.native_recovery_backup_confirmed),
            resources.getString(R.string.native_recovery_backup_confirmed_body), NativeVizorGlyph.CHECK,
            if (dark) VaultFoundationTokens.Dark.ok else VaultFoundationTokens.Light.ok, backupPresentation = true)
        pinPrimary(button(resources.getString(R.string.native_recovery_save_wallet), true) {
            mutate { protectVault() }
        }.apply { id = R.id.vault_native_recovery_primary })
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
        val retired: (Result<Unit>) -> Unit = { cleanup ->
            val returnCover = NativeEntryMotion.installFlutterReturnCover(this)
            (parent as? ViewGroup)?.removeView(this)
            hiddenSiblings.forEach { (view, previous) -> view.importantForAccessibility = previous }
            hiddenSiblings.clear()
            NativeEntryMotion.revealFlutter(returnCover)
            callback?.invoke(if (cleanup.isSuccess) result else failure(VaultFailureCode.STORAGE))
        }
        val retire: () -> Unit = {
            retirementAfterCheck = null
            val finishCleanup: (Result<Unit>) -> Unit = { draft ->
                val token = setupAuthorization
                setupAuthorization = null
                if (token == null) retired(draft)
                else coordinator.releaseRecoveryPIN(token) { pin ->
                    retired(if (draft.isSuccess) pin else draft)
                }
            }
            if (recoverySession != null) submission.cancel(finishCleanup)
            else finishCleanup(Result.success(Unit))
        }
        if (setupCheckPending) {
            retirementAfterCheck = retire
            cancelSetupCheck?.invoke()
        } else retire()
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
        editWordTitle = null
        restoreProgress = null
        inputError = null
        prefixView = null
        wordInputCard = null; wordInputNumber = null
        matches = null
        primary = null
        revealHeading = null
        revealRange = null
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

    private fun mountBackupProgressBar(fraction: Float): NativeSetupProgress =
        NativeSetupProgress(context, NativeSetupProgress.Step.BACKUP).apply {
            update(fraction)
            mountRecoveryBar(null, leading = true, label = R.string.native_wallet_back,
                progress = this, action = ::close)
        }

    private fun mountRecoveryBar(title: Int?, leading: Boolean, label: Int = R.string.native_cancel,
                                 controlId: Int = R.id.vault_native_recovery_close,
                                 progress: NativeSetupProgress? = null, action: () -> Unit): TextView {
        val control = nativeSecretWordClose(activity, resources.getString(label), ground, heading) {
            if (!closed) action()
        }.apply {
            id = controlId
            if (leading) setImageResource(R.drawable.vault_icon_back)
        }
        closeControl = control
        val bar = NativeRecoveryTitleBar(context, title?.let(resources::getString).orEmpty(), control, leading, progress)
        if (title != null) bar.title.id = R.id.vault_native_recovery_title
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
        val header = NativeRecoveryTitleBar(
            context, resources.getString(R.string.native_recovery_restore_wallet), back, leading = true,
        )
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

    private fun renderStatus(
        title: String, message: String?, glyph: NativeVizorGlyph, ink: Int,
        backupPresentation: Boolean = false, backupProgress: Float? = null,
    ) {
        if (backupProgress != null) mountBackupProgressBar(backupProgress) else mountHeader(null)
        column.gravity = Gravity.CENTER
        (column.layoutParams as LayoutParams).height = LayoutParams.MATCH_PARENT
        val badgeSize = if (backupPresentation) 72 else 64
        val badge = nativeVizorGlyph(context, glyph, ink, circled = !backupPresentation)
        if (backupPresentation) {
            val tone = if (glyph == NativeVizorGlyph.CHECK) {
                if (dark) VaultFoundationTokens.Dark.okSoft else VaultFoundationTokens.Light.okSoft
            } else if (dark) VaultFoundationTokens.Dark.warnSoft else VaultFoundationTokens.Light.warnSoft
            badge.background = GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(tone) }
            badge.setPadding(dp(18), dp(18), dp(18), dp(18))
        }
        column.addView(badge,
            LinearLayout.LayoutParams(dp(badgeSize), dp(badgeSize)).apply { gravity = Gravity.CENTER_HORIZONTAL })
        val headingView = if (backupPresentation) {
            NativeVizorText(context, VaultFoundationTokens.title, wholeWordFloorSp = 16f)
        } else {
            NativeVizorTitle(context, 28f, NativeVizorTitleRole.STATUS).apply { typeface = style.title }
        }
        column.addView(headingView.apply {
            text = title; setTextColor(heading); gravity = Gravity.CENTER
            isAccessibilityHeading = true; isSaveEnabled = false
            id = R.id.vault_native_recovery_title
        }, rowParams(20))
        message?.let {
            val detail = if (backupPresentation) NativeVizorText(context, VaultFoundationTokens.body).apply {
                text = it; setTextColor(secondary); isSaveEnabled = false
            } else text(it, 16f, regular, body, 0)
            column.addView(detail.apply {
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

    private inner class WordView(
        private val position: Int,
        editable: Boolean = false,
        inPhraseCard: Boolean = false,
        readOnlyPhrase: Boolean = false,
    ) :
        NativeSecretWordCell(activity, position, if (inPhraseCard) medium else style.mono, base,
            if (inPhraseCard) style.phraseWord else heading, if (inPhraseCard) style.phraseNumber else secondary,
            inPhraseCard, readOnlyPhrase, editableReview = editable) {
        init {
            if (editable) {
                isClickable = true
                isFocusable = true
                background = nativeRecoveryControl(android.graphics.Color.TRANSPARENT, style.phraseWord,
                    dp(10).toFloat(), dp(2), rippleAlpha = 0x1F)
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
            R.string.native_recovery_word_number,
            position + 1,
        )
    }


    private fun text(value: String, size: Float, face: Typeface, ink: Int, top: Int) = NativeVizorText(context, size, if (size == 14f) 21f else if (size == 16f || size == 15f) 22f else size + 4f).apply {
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
                                   outline: Int? = null, outlineWidth: Int = maxOf(1, focusWidth / 2),
                                   rippleAlpha: Int = 0x33): RippleDrawable {
    fun surface(focused: Boolean) = GradientDrawable().apply {
        setColor(fill); cornerRadius = radius
        if (focused || outline != null) setStroke(if (focused) focusWidth else outlineWidth, if (focused) ink else outline ?: ink)
    }
    val states = StateListDrawable().apply {
        addState(intArrayOf(android.R.attr.state_enabled, android.R.attr.state_focused), surface(true))
        addState(intArrayOf(), surface(false))
    }
    val mask = GradientDrawable().apply { setColor(android.graphics.Color.WHITE); cornerRadius = radius }
    return RippleDrawable(ColorStateList.valueOf((ink and 0x00ffffff) or (rippleAlpha shl 24)), states, mask)
}
