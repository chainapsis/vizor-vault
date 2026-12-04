package com.keplr.vizor.vault

import android.app.Activity
import android.content.Context
import android.content.res.Configuration
import android.content.res.ColorStateList
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.graphics.drawable.StateListDrawable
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
import android.view.DragEvent
import android.view.Menu
import android.view.MenuItem
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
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
import android.widget.HorizontalScrollView
import android.widget.TextView
import android.widget.ProgressBar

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
    private val mode: AndroidRecoverySession.Mode,
    private val setupMethod: WalletCredentialMethod = WalletCredentialMethod.PIN,
    private val setupUseBiometrics: Boolean = false,
    private val publicPhase: (SetupBackupPhase, Boolean) -> Unit,
    private var completion: ((Result<Unit>) -> Unit)?,
) : FrameLayout(AppAppearance.themedContext(activity)), AutoCloseable, NativeAppearanceSurface {
    constructor(
        activity: Activity,
        session: AndroidRecoverySession,
        profile: AndroidVaultProfile,
        coordinator: AndroidVaultCoordinator,
        idle: AndroidIdlePreferenceController? = null,
        publicPhase: (SetupBackupPhase, Boolean) -> Unit,
        completion: (Result<Unit>) -> Unit,
    ) : this(activity, { session }, profile, coordinator, idle, false, session.mode,
        publicPhase = publicPhase, completion = completion)

    private var recoverySession: AndroidRecoverySession? = null
    private val session get() = checkNotNull(recoverySession)
    private var setupAuthorization: ByteArray? = null
    private var cancelSetupCheck: (() -> Unit)? = null
    private var setupCheckPending = false
    private var retirementAfterCheck: (() -> Unit)? = null

    private val dark get() = resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
    private val style = NativeVizorStyle(context)
    private val ground get() = style.ground
    private val base get() = style.base
    private val heading get() = style.heading
    private val body get() = style.body
    private val secondary get() = style.secondary
    private val errorInk get() = if (dark) VaultFoundationTokens.Dark.danger else VaultFoundationTokens.Light.danger
    private val buttonFill get() = style.control
    private val buttonInk get() = style.onControl
    private val disabledFill get() = style.raised
    private val appearance = NativeAppearanceBindings()
    private val enteredAppearance = NativeAppearanceBindings()
    private val suggestionAppearance = NativeAppearanceBindings()
    private var registeringSuggestions = false
    private val regular = Typeface.createFromAsset(activity.assets, "flutter_assets/assets/fonts/Geist-Regular.ttf")
    private val medium = Typeface.createFromAsset(activity.assets, "flutter_assets/assets/fonts/Geist-Medium.ttf")
    private val semibold = Typeface.createFromAsset(activity.assets, "flutter_assets/assets/fonts/Geist-SemiBold.ttf")
    private val scroll = NativeEdgeFadeScrollView(context)
    private val content = FrameLayout(context)
    private val column = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
    private var closeControl: View? = null
    private var closed = false
    private var publicDetached = false
    private var publicBackupPhase: SetupBackupPhase? = null
    private var presentationParent: ViewGroup? = null
    val isPubliclyDetached get() = publicDetached && parent == null && passcodeOverlay == null &&
        biometricPrompt == null && !setupCheckPending && enteredWords == null && column.childCount == 0
    private var setupWordsRevealed = false
    private var passcodeOverlay:WalletCredentialOverlay?=null
    private var setupCredentialMethod = WalletCredentialMethod.PIN
    private var setupBiometricNotice: String? = null
    private var wantsBiometrics = false
    private var biometricEnrollment: AndroidVaultBiometrics.PendingEnrollment? = null
    private var biometricPrompt: AutoCloseable? = null
    private val submission by lazy { AndroidRecoverySubmission(session, profile, coordinator, ::retrySetup) }
    val acceptedCreateSave get() = mode == AndroidRecoverySession.Mode.CREATE &&
        recoverySession != null && submission.wasAccepted
    private var restoreProgress: NativeSetupProgress? = null
    private var wordInputNumber: TextView? = null
    private var wordInputCard: LinearLayout? = null
    private var wordInputRing: View? = null
    private var departingWord: View? = null
    private var departingPosition: Int? = null
    private var stackPosition = 0.0
    private var stackVelocity = 0.0
    private var backupStatusPresentation = false
    private var wordStack: FrameLayout? = null
    private var previousWord: View? = null
    private var viewEntered: View? = null
    private var enteredWords: ViewGroup? = null
    private val enteredAccessibility = mutableListOf<Pair<View, Int>>()
    private var presentationGeneration = 0L
    private var quizFeedback: Runnable? = null
    private var quizBusy = false
    private var quizShake: android.animation.ValueAnimator? = null
    private var restoreMotion: android.animation.ValueAnimator? = null
    private var safeBottom = 0
    private var inputError: View? = null
    private var prefixView: View? = null
    private var prefixInput: EditText? = null
    private var updatingPrefixInput = false
    private var matches: LinearLayout? = null
    private var entryHeader: LinearLayout? = null
    private var suggestionBar: HorizontalScrollView? = null
    private var primary: Button? = null
    private var retainCommitSurface = false
    private var commitSurfaceBusy = false
    private var commitSpinner: ProgressBar? = null
    private var setupRetryAction: (() -> Boolean)? = null
    private var setupRetryReason: VaultFailureCode? = null
    private var restoreError = false
    private val usesNativeResultLayout: Boolean
        get() {
            if (setupRetryReason != null) return true
            val current = recoverySession ?: return false
            return current.phase == AndroidRecoverySession.Phase.COMMITTING ||
                (current.phase == AndroidRecoverySession.Phase.CONFIRMING && current.quizVerified && !quizBusy) ||
                (current.phase == AndroidRecoverySession.Phase.ENTERING && restoreError)
        }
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
            safeBottom = bars.bottom
            setPadding(bars.left, bars.top, bars.right, maxOf(bars.bottom, ime.bottom))
            updateEnteredCoverInsets()
            primary?.takeIf { it.parent === this }?.let { dock ->
                (dock.layoutParams as LayoutParams).bottomMargin = dockBottomMargin()
                dock.requestLayout()
            }
            for (control in listOfNotNull(previousWord, suggestionBar)) {
                (control.layoutParams as? LayoutParams)?.let { it.bottomMargin = dockBottomMargin(); control.requestLayout() }
            }
            post { keepRecoveryControlVisible() }
            insets
        }
        backupStatusPresentation = false
        column.setPadding(dp(24), dp(20), dp(24), dp(24))
        column.id = View.generateViewId()
        scroll.isSaveEnabled = false
        scroll.isFillViewport = true
        content.addView(column, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        scroll.addView(content, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        addView(scroll, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        if (!pinFirst) {
            recoverySession = newSession()
        }
    }

    fun present(parent: ViewGroup) {
        check(Looper.myLooper() == Looper.getMainLooper())
        check(!closed && this.parent == null)
        val continuingPublicBackup = publicDetached && mode == AndroidRecoverySession.Mode.CREATE &&
            recoverySession?.phase == AndroidRecoverySession.Phase.REVEALING
        presentationParent = parent
        publicDetached = false
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_AUTO
        repeat(parent.childCount) { index ->
            val child = parent.getChildAt(index)
            hiddenSiblings.add(child to child.importantForAccessibility)
            child.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        }
        wordPrivacyNotice.beforeReveal(parent)
        parent.addView(this, ViewGroup.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        updateKeepAwake()
        NativeEntryMotion.showContent(this)
        if (continuingPublicBackup) {
            // Public chrome already occupied these bounds; only words unmask.
            NativeEntryMotion.cancel(this)
            alpha = 1f
            translationY = 0f
        }
        requestApplyInsets()
        requestFocus()
        if (pinFirst && recoverySession == null) {
            setupCredentialMethod = setupMethod
            wantsBiometrics = setupUseBiometrics
            presentSetupCredential(parent, setupMethod)
        }
        else {
            render()
            if (!publicDetached && session.phase == AndroidRecoverySession.Phase.REVEALING)
                requestAccessibilityFocus(revealHeading, session.phase)
        }
    }

    /** Called beneath an already installed opaque public-frame cover, never terminal close. */
    fun detachForPublic(): Boolean {
        if (closed || passcodeOverlay != null || biometricPrompt != null || setupCheckPending) return false
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        clearFocus()
        clearColumn()
        publicDetached = true
        (parent as? ViewGroup)?.removeView(this)
        hiddenSiblings.forEach { (view, previous) -> view.importantForAccessibility = previous }
        hiddenSiblings.clear()
        updateKeepAwake()
        return isPubliclyDetached
    }

    fun continuePublicBackup(action: String) {
        if (closed || !isPubliclyDetached || mode != AndroidRecoverySession.Mode.CREATE)
            throw VaultFailure(VaultFailureCode.CANCELLED)
        session.requireLive()
        when (action) {
            "revealWords" -> {
                if (publicBackupPhase != SetupBackupPhase.INTRODUCTION || session.phase != AndroidRecoverySession.Phase.REVEALING)
                    throw VaultFailure(VaultFailureCode.CANCELLED)
                setupWordsRevealed = true
                publicBackupPhase = null
                present(checkNotNull(presentationParent))
            }
            "showWordsAgain" -> {
                if (publicBackupPhase != SetupBackupPhase.EXHAUSTED || session.phase != AndroidRecoverySession.Phase.EXHAUSTED)
                    throw VaultFailure(VaultFailureCode.CANCELLED)
                session.returnToQuizWords()
                setupWordsRevealed = true
                restoreError = false
                publicBackupPhase = null
                present(checkNotNull(presentationParent))
            }
            "save" -> {
                if (publicBackupPhase != SetupBackupPhase.CONFIRMED || !session.quizVerified)
                    throw VaultFailure(VaultFailureCode.CANCELLED)
                protectVault()
            }
            else -> throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        }
    }

    override fun close() = finish(failure(if (recoverySession?.phase == AndroidRecoverySession.Phase.EXHAUSTED)
        VaultFailureCode.BACKUP_EXHAUSTED else VaultFailureCode.CANCELLED))

    fun handleBack(): Boolean {
        if (closed || publicDetached) return false
        passcodeOverlay?.let { return it.handleBack() }
        if (commitSurfaceBusy) return true
        if (enteredWords != null) { hideEnteredWords(); return true }
        if (imeVisible) {
            prefixInput?.windowToken?.let {
                activity.getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(it, 0)
            }
            imeVisible = false
            return true
        }
        close()
        return true
    }

    override fun onInterceptTouchEvent(event: MotionEvent): Boolean =
        commitSurfaceBusy || super.onInterceptTouchEvent(event)

    override fun onTouchEvent(event: MotionEvent): Boolean =
        commitSurfaceBusy || super.onTouchEvent(event)

    fun interrupt() = finish(failure(if (recoverySession?.phase == AndroidRecoverySession.Phase.COMMITTING)
        VaultFailureCode.INACTIVE else VaultFailureCode.RECOVERY_INTERRUPTED))

    fun cancelSetup(reason: VaultFailureCode) {
        when (reason) {
            VaultFailureCode.CANCELLED -> close()
            VaultFailureCode.INACTIVE, VaultFailureCode.RECOVERY_INTERRUPTED -> interrupt()
            else -> finish(failure(reason))
        }
    }

    private fun updateKeepAwake() {
        val secretVisible = !closed && parent != null && recoverySession?.phase in setOf(
            AndroidRecoverySession.Phase.ENTERING, AndroidRecoverySession.Phase.REVEALING,
            AndroidRecoverySession.Phase.CONFIRMING,
            AndroidRecoverySession.Phase.READY_TO_PROTECT,
        )
        if (secretVisible) idle?.beginSecret(wakeOwner) else idle?.endSecret(wakeOwner)
    }

    override fun onDetachedFromWindow() {
        if (!closed && !publicDetached) close()
        super.onDetachedFromWindow()
    }

    private fun render() {
        val nextPublic = when {
            setupRetryReason != null -> null
            mode == AndroidRecoverySession.Mode.CREATE && session.phase == AndroidRecoverySession.Phase.REVEALING && !setupWordsRevealed -> SetupBackupPhase.INTRODUCTION
            mode == AndroidRecoverySession.Mode.CREATE && session.quizVerified -> SetupBackupPhase.CONFIRMED
            mode == AndroidRecoverySession.Mode.CREATE && session.phase == AndroidRecoverySession.Phase.EXHAUSTED -> SetupBackupPhase.EXHAUSTED
            mode == AndroidRecoverySession.Mode.CREATE && session.phase == AndroidRecoverySession.Phase.COMMITTING && submission.hasAcceptedWork -> SetupBackupPhase.SAVING
            else -> null
        }
        if (nextPublic != null) {
            if (publicBackupPhase != nextPublic) {
                publicBackupPhase = nextPublic
                publicPhase(nextPublic, nextPublic == SetupBackupPhase.INTRODUCTION && setupBiometricNotice != null)
            }
            return
        }
        if (retainCommitSurface && setupRetryReason == null &&
            recoverySession?.phase == AndroidRecoverySession.Phase.COMMITTING) {
            showCommitBusy()
            return
        }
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
                renderQuiz()
            AndroidRecoverySession.Phase.READY_TO_PROTECT -> renderReadyToProtect()
            AndroidRecoverySession.Phase.EXHAUSTED -> Unit
            AndroidRecoverySession.Phase.COMMITTING -> {
                renderStatus(resources.getString(R.string.native_recovery_protecting_title),
                    null, NativeVizorGlyph.LOCK, heading, committing = true)
            }
            AndroidRecoverySession.Phase.CLOSED -> Unit
        }
        setupBiometricNotice?.takeUnless { session.phase == AndroidRecoverySession.Phase.REVEALING }?.let { notice ->
            column.addView(NativeVizorText(context, VaultFoundationTokens.callout).apply {
                text = notice; bindAppearanceText { secondary }; gravity = Gravity.CENTER
                accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_POLITE
            }, rowParams(12))
        }
    }

    private fun renderReveal() {
        column.setPadding(dp(24), dp(16), dp(24), dp(16))
        mountBackupProgressBar(0.08f)
        val intro = NativeSeedPhraseIntroduction(context, setup = true)
        revealHeading = intro.title
        intro.title.id = R.id.vault_native_recovery_title
        column.addView(intro, rowParams(0))
        if (setupBiometricNotice != null) {
            column.addView(NativeDashedNotice(context,
                text = R.string.native_biometric_setup_settings_later,
                icon = NativeVizorGlyph.WARNING), rowParams(20))
        }
        check(setupWordsRevealed)
        val cells = List(24) { position ->
            WordView(position, inPhraseCard = true, readOnlyPhrase = true).apply {
                cover()
                post { if (!closed && isAttachedToWindow) reveal() }
            }
        }
        column.addView(NativeSeedPhraseCard(activity, null, cells,
            readOnlyPhrase = true, setupBackup = true), rowParams(if (setupBiometricNotice != null) 16 else 20))
        column.addView(NativeDashedNotice(context, trackingScalesWithText = false), rowParams(16))
        pinPrimary(button(resources.getString(R.string.native_recovery_write_done), true) {
            if (!setupWordsRevealed || session.phase != AndroidRecoverySession.Phase.REVEALING) return@button
            mutate {
                session.startQuiz()
                setupWordsRevealed = false
                render()
                scroll.scrollTo(0, 0)
            }
        }.apply { id = R.id.vault_native_recovery_primary })
    }

    private fun renderQuiz() {
        val index = session.quizIndex ?: return
        mountBackupProgressBar(NativeSetupProgress.backupFraction(index))
        column.addView(NativeVizorText(context, VaultFoundationTokens.title, wholeWordFloorSp = 16f, trackingScalesWithText = usesNativeResultLayout).apply {
            text = resources.nativeFormat(R.string.native_recovery_quiz_select, index + 1)
            gravity = Gravity.CENTER
            isSaveEnabled = false
            isAccessibilityHeading = true
            bindAppearanceText { heading }
        }, rowParams(16))
        column.addView(NativeVizorText(context, VaultFoundationTokens.body, trackingScalesWithText = usesNativeResultLayout).apply {
            text = resources.getString(R.string.native_recovery_quiz_instructions)
            gravity = Gravity.CENTER
            isSaveEnabled = false
            bindAppearanceText { secondary }
        }, rowParams(10))
        val generation = session.quizGeneration
        for (position in 0..4) {
            val word = checkNotNull(session.quizOption(position))
            val choice = button(word, false) {
                if (session.quizGeneration != generation) return@button
                if (quizBusy) return@button
                mutate {
                    // Verification and attempt accounting happen before cosmetic feedback.
                    session.chooseQuiz(generation, position)
                    showQuizFeedback(position, generation)
                }
            }.apply {
                tag = "backup-option-" + (position + 1)
                minHeight = dp(58)
                textSize = 19f
                letterSpacing = nativeLogicalTracking(context, -0.2f, textSize)
                typeface = VaultFoundationTokens.headline.typeface()
                gravity = Gravity.START or Gravity.CENTER_VERTICAL
                setPadding(dp(18), dp(12), dp(18), dp(12))
                val chevron = context.getDrawable(R.drawable.vault_icon_chevron_right)?.mutate()?.apply {
                    setBounds(0, 0, dp(22), dp(22))
                }
                setCompoundDrawablesRelative(null, null, chevron, null)
                bindAppearance {
                    setTextColor(heading)
                    background = nativeRecoveryControl(base, heading, dp(18).toFloat(), dp(2))
                    elevation = if (dark) 0f else dp(2).toFloat()
                    compoundDrawablesRelative[2]?.setTint(secondary)
                }
                translationZ = 0f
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
        val tries = NativeVizorText(context, VaultFoundationTokens.headline, trackingScalesWithText = usesNativeResultLayout).apply {
            tag = "quiz-tries"
            text = if (session.quizTriesLeft == 1)
                resources.getString(R.string.native_recovery_quiz_one_try)
            else resources.nativeFormat(R.string.native_recovery_quiz_tries, session.quizTriesLeft)
            gravity = Gravity.CENTER
            isSaveEnabled = false
            bindAppearanceText { secondary }
        }
        column.addView(tries, rowParams(16))
        if (session.quizWrong) tries.announceForAccessibility(tries.text)
    }

    private fun showQuizFeedback(position: Int, sourceGeneration: Long) {
        quizBusy = true
        val correct = !session.quizWrong && session.phase != AndroidRecoverySession.Phase.EXHAUSTED
        val choices = (0 until column.childCount).map { column.getChildAt(it) }
            .filterIsInstance<Button>().filter { it.tag?.toString()?.startsWith("backup-option-") == true }
        choices.forEach { it.isClickable = false }
        choices.getOrNull(position)?.let { selected ->
            val symbol = context.getDrawable(if (correct) R.drawable.vault_icon_check else R.drawable.vault_icon_close)?.mutate()
            symbol?.setBounds(0, 0, dp(22), dp(22))
            selected.setCompoundDrawablesRelative(null, null, symbol, null)
            selected.bindAppearance {
                val ink = if (correct) {
                    if (dark) VaultFoundationTokens.Dark.ok else VaultFoundationTokens.Light.ok
                } else errorInk
                val fill = if (correct) {
                    if (dark) VaultFoundationTokens.Dark.okSoft else VaultFoundationTokens.Light.okSoft
                } else if (dark) VaultFoundationTokens.Dark.dangerSoft else VaultFoundationTokens.Light.dangerSoft
                setTextColor(ink)
                background = nativeRecoveryControl(fill, ink, dp(18).toFloat(), dp(2))
                compoundDrawablesRelative[2]?.setTint(ink)
            }
            selected.performHapticFeedback(if (correct) android.view.HapticFeedbackConstants.KEYBOARD_TAP
                else android.view.HapticFeedbackConstants.REJECT)
            if (!correct && android.animation.ValueAnimator.areAnimatorsEnabled()) {
                quizShake = android.animation.ValueAnimator.ofFloat(0f, 1f).apply {
                    duration = 420; interpolator = android.view.animation.LinearInterpolator()
                    addUpdateListener {
                        val t = it.animatedValue as Float
                        val x = (kotlin.math.sin(t * Math.PI * 6) * dp(10) * (1 - t)).toFloat()
                        choices.forEach { row -> row.translationX = x }
                    }
                    start()
                }
            }
        }
        (column.findViewWithTag<View>("quiz-tries") as? TextView)?.apply {
            text = if (session.quizTriesLeft == 1) resources.getString(R.string.native_recovery_quiz_one_try)
                else resources.nativeFormat(R.string.native_recovery_quiz_tries, session.quizTriesLeft)
            if (!correct) bindAppearanceText { errorInk }
        }
        val fence = presentationGeneration
        val nextGeneration = session.quizGeneration
        val nextPhase = session.phase
        quizFeedback = Runnable {
            if (closed || presentationGeneration != fence || session.quizGeneration != nextGeneration ||
                session.phase != nextPhase || sourceGeneration >= nextGeneration) return@Runnable
            quizFeedback = null
            mutate {
                render(); scroll.scrollTo(0, 0)
                if (!publicDetached && android.animation.ValueAnimator.areAnimatorsEnabled()) {
                    column.alpha = 0f; column.translationY = dp(8).toFloat()
                    column.animate().alpha(1f).translationY(0f).setDuration(280)
                        .setInterpolator(android.view.animation.PathInterpolator(0.23f, 1f, 0.32f, 1f)).start()
                }
            }
        }.also { postDelayed(it, if (correct) 260 else 520) }
    }

    private fun addRestoreNavigation() {
        previousWord = nativeSecretWordClose(context, resources.getString(R.string.native_recovery_previous_word), ground, heading,
            R.drawable.vault_icon_back) { previousRestoreWord() }.apply {
            bindAppearance {
                imageTintList = ColorStateList.valueOf(heading)
                background = nativeRecoveryControl(base, heading, dp(27).toFloat(), dp(2))
                elevation = if (dark) 0f else dp(2).toFloat()
            }
            visibility = if (session.selectedCount > 0) View.VISIBLE else View.INVISIBLE
        }.also { addView(it, LayoutParams(dp(54), dp(54), Gravity.BOTTOM or Gravity.START).apply {
            leftMargin = dp(24); bottomMargin = dockBottomMargin()
        }) }
        viewEntered = button(resources.getString(R.string.native_recovery_view_entered), false) { showEnteredWords() }.apply {
            typeface = VaultFoundationTokens.headline.typeface(); letterSpacing = nativeLogicalTracking(context, -0.41f, textSize)
            setLineSpacing(TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, 24f, resources.displayMetrics) - paint.fontSpacing, 1f)
            visibility = if (session.selectedCount > 0) View.VISIBLE else View.INVISIBLE
        }.also { column.addView(it, rowParams(12).apply { height = dp(44) }) }
        suggestionBar?.let { bar ->
            (bar.parent as? ViewGroup)?.removeView(bar)
            addView(bar, LayoutParams(LayoutParams.MATCH_PARENT, dp(54), Gravity.BOTTOM).apply {
                setMargins(dp(24), 0, dp(24), dockBottomMargin())
            })
        }
    }

    private fun cancelRestoreMotion() {
        restoreMotion?.removeAllListeners(); restoreMotion?.removeAllUpdateListeners(); restoreMotion?.cancel(); restoreMotion = null
        departingWord?.let { (it.parent as? ViewGroup)?.removeView(it) }; departingWord = null; departingPosition = null
        stackPosition = session.selectedCount.toDouble(); stackVelocity = 0.0
        wordInputCard?.let { it.alpha = 1f; it.translationY = 0f; it.scaleX = 1f; it.scaleY = 1f; for (i in 0 until it.childCount) it.getChildAt(i).alpha = 1f }
        updateRestorePlates()
    }
    private fun updateRestorePlates() {
        val pressed = if (dark) VaultFoundationTokens.Dark.surfacePressed else VaultFoundationTokens.Light.surfacePressed
        wordStack?.let { stack ->
            for (i in 0 until stack.childCount) {
                val plate = stack.getChildAt(i)
                val slot = (plate.tag as? Int)?.minus(100) ?: continue
                if (slot !in 0..3) continue
                val place = (kotlin.math.floor(stackPosition) + slot - stackPosition).toFloat()
                plate.translationY = dp(if (place < 0) 28 else 15) * place
                val scale = if (place < 0) 1 + .04f * place else 1 - .05f * place
                plate.scaleX = scale; plate.scaleY = scale
                plate.alpha = (if (place < 0) 1 + place / .45f else 3 - place).coerceIn(0f, 1f)
                (plate.background as? GradientDrawable)?.setColor(android.animation.ArgbEvaluator().evaluate((place / 2).coerceIn(0f, 1f), base, pressed) as Int)
            }
        }
    }
    private fun animateWordAdvance() {
        // Public animation position/velocity continue across rapid appends, as in _springTo.
        restoreMotion?.removeAllListeners(); restoreMotion?.removeAllUpdateListeners(); restoreMotion?.cancel()
        val card = wordInputCard ?: return
        if (closed || session.readyForConfirmation || !android.animation.ValueAnimator.areAnimatorsEnabled()) { cancelRestoreMotion(); return }
        val stack = wordStack ?: return
        val generation = presentationGeneration
        val target = session.selectedCount.toDouble()
        val start = stackPosition - target
        val velocity = stackVelocity
        val omega = 2 * Math.PI / 0.5
        val coefficient = velocity + omega * start
        restoreMotion = android.animation.ValueAnimator.ofFloat(0f, 1f).apply {
            duration = 800; interpolator = android.view.animation.LinearInterpolator()
            addUpdateListener {
                if (closed || generation != presentationGeneration || wordInputCard !== card) return@addUpdateListener
                val seconds = it.currentPlayTime / 1000.0
                val decay = kotlin.math.exp(-omega * seconds)
                stackPosition = target + (start + coefficient * seconds) * decay
                stackVelocity = (velocity - omega * coefficient * seconds) * decay
                val d = (target - stackPosition).toFloat()
                card.translationY = dp(if (d < 0) 28 else 15) * d
                val scale = if (d < 0) 1 + .04f * d else 1 - .05f * d
                card.scaleX = scale; card.scaleY = scale; card.alpha = 1f
                for (i in 0 until card.childCount) card.getChildAt(i).alpha = ((.45f - kotlin.math.abs(d)) / .45f).coerceIn(0f, 1f)
                updateRestorePlates()
                val index = kotlin.math.round(stackPosition).toInt()
                val delta = index - stackPosition
                val visible = index in 0 until session.selectedCount && kotlin.math.abs(delta) < .45
                if (!visible || departingPosition != index) {
                    departingWord?.let(stack::removeView); departingWord = null; departingPosition = null
                }
                if (visible) {
                    val old = departingWord ?: WordView(index, enteredReview = true, restoreCard = true).apply {
                        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS; isFocusable = false
                        stack.addView(this, stack.indexOfChild(wordInputRing), LayoutParams(LayoutParams.MATCH_PARENT, card.height.coerceAtLeast(dp(68))))
                        departingWord = this; departingPosition = index
                    }
                    old.translationY = (dp(if (delta < 0) 28 else 15) * delta).toFloat()
                    val oldScale = (if (delta < 0) 1 + .04 * delta else 1 - .05 * delta).toFloat()
                    old.scaleX = oldScale; old.scaleY = oldScale
                    val content = ((.45 - kotlin.math.abs(delta)) / .45).coerceIn(0.0, 1.0)
                    val opacity = (if (delta < 0) 1 + delta / .45 else 3 - delta).coerceIn(0.0, 1.0)
                    old.alpha = (content * opacity).toFloat()
                }
            }
            addListener(object : android.animation.AnimatorListenerAdapter() {
                override fun onAnimationEnd(animation: android.animation.Animator) {
                    if (!closed && generation == presentationGeneration) cancelRestoreMotion()
                }
            })
            start()
        }
    }

    private fun previousRestoreWord() {
        if (closed || session.phase != AndroidRecoverySession.Phase.ENTERING || session.selectedCount == 0) return
        mutate {
            updatingPrefixInput = true; prefixInput?.setText(""); updatingPrefixInput = false
            session.replacePrefix(""); session.eraseLast(); restoreError = false
            performHapticFeedback(android.view.HapticFeedbackConstants.KEYBOARD_TAP)
            cancelRestoreMotion()
            refreshInput(); prefixInput?.requestFocus()
        }
    }

    private fun showEnteredWords() {
        if (closed || enteredWords != null || session.phase != AndroidRecoverySession.Phase.ENTERING) return
        prefixInput?.windowToken?.let { activity.getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(it, 0) }
        cancelRestoreMotion()
        val panel = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL; isSaveEnabled = false; isClickable = true
            importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
            importantForContentCapture = IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
            setPadding(dp(24), 0, dp(24), safeBottom)
            bindEnteredAppearance {
                background = GradientDrawable().apply {
                    setColor(ground); val radius = dp(28).toFloat()
                    cornerRadii = floatArrayOf(radius, radius, radius, radius, 0f, 0f, 0f, 0f)
                }
            }
        }
        val gripRegion = FrameLayout(context)
        val grip = View(context).apply {
            bindEnteredAppearance {
                background = GradientDrawable().apply {
                    setColor((heading and 0x00ffffff) or (102 shl 24)); cornerRadius = dp(2).toFloat()
                }
            }
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        gripRegion.addView(grip, LayoutParams(dp(32), dp(4), Gravity.CENTER))
        panel.addView(gripRegion, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, dp(48)))
        val title = NativeVizorText(context, VaultFoundationTokens.title2, trackingScalesWithText = false).apply {
            setText(R.string.native_recovery_entered_words); bindEnteredAppearanceText { heading }; gravity = Gravity.CENTER
            isAccessibilityHeading = true; isSaveEnabled = false
        }
        panel.addView(title, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        panel.addView(NativeVizorText(context, VaultFoundationTokens.callout, trackingScalesWithText = false).apply {
            text = resources.nativeFormat(R.string.native_recovery_entered_count, session.selectedCount)
            bindEnteredAppearanceText { secondary }; gravity = Gravity.CENTER; isSaveEnabled = false
        }, rowParams(4).apply { bottomMargin = dp(8) })
        val list = android.widget.ScrollView(context).apply { isSaveEnabled = false; setPadding(0, dp(16), 0, dp(32)); clipToPadding = true }
        val rows = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL; isSaveEnabled = false }
        // Views resolve one existing index on draw. No phrase/string/word list is assembled.
        repeat(12) { rowIndex ->
            val row = LinearLayout(context).apply { orientation = LinearLayout.HORIZONTAL; isSaveEnabled = false }
            for (position in intArrayOf(rowIndex, rowIndex + 12)) {
                row.addView(WordView(position, enteredReview = true).apply { isActivated = position == session.selectedCount }, LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f).apply { if (position >= 12) marginStart = dp(20) })
            }
            rows.addView(row)
        }
        list.addView(rows); panel.addView(list, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, 0, 1f))
        for (underlying in listOfNotNull(scroll, entryHeader, primary, previousWord, suggestionBar)) {
            enteredAccessibility.add(underlying to underlying.importantForAccessibility)
            underlying.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        }
        val cover = FrameLayout(context).apply {
            isSaveEnabled = false; isClickable = true; filterTouchesWhenObscured = true
            importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
            importantForContentCapture = IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
            contentDescription = resources.getString(R.string.native_cancel)
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_YES; isFocusable = true
            elevation = dp(8).toFloat()
            setBackgroundColor(0x33000000); setOnClickListener { hideEnteredWords() }
        }
        cover.addView(panel, LayoutParams(LayoutParams.MATCH_PARENT, (height * 0.5f).toInt(), Gravity.BOTTOM))
        var dragY = 0f
        var dragHeight = 0
        val drag = View.OnTouchListener { _, event ->
            when (event.actionMasked) {
                android.view.MotionEvent.ACTION_DOWN -> { dragY = event.rawY; dragHeight = panel.height; true }
                android.view.MotionEvent.ACTION_MOVE -> {
                    panel.layoutParams = (panel.layoutParams as LayoutParams).apply {
                        height = (dragHeight + dragY - event.rawY).toInt().coerceIn((this@AndroidRecoveryOverlay.height * 0.25f).toInt(), (this@AndroidRecoveryOverlay.height * 0.92f).toInt())
                    }; true
                }
                android.view.MotionEvent.ACTION_UP -> {
                    if (panel.height < this@AndroidRecoveryOverlay.height * 0.375f) hideEnteredWords()
                    else panel.layoutParams = (panel.layoutParams as LayoutParams).apply {
                        height = (this@AndroidRecoveryOverlay.height * if (panel.height > this@AndroidRecoveryOverlay.height * 0.71f) 0.92f else 0.5f).toInt()
                    }
                    true
                }
                else -> true
            }
        }
        gripRegion.setOnTouchListener(drag); title.setOnTouchListener(drag)
        enteredWords = cover
        addView(cover, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        updateEnteredCoverInsets()
        panel.requestFocus()
    }

    private fun updateEnteredCoverInsets() {
        val cover = enteredWords ?: return
        (cover.layoutParams as? LayoutParams)?.let {
            it.setMargins(-paddingLeft, -paddingTop, -paddingRight, -paddingBottom)
            cover.layoutParams = it
        }
        (cover.getChildAt(0) as? ViewGroup)?.setPadding(dp(24), 0, dp(24), safeBottom)
    }

    private fun hideEnteredWords() {
        enteredWords?.let { it.removeAllViews(); removeView(it) }; enteredWords = null
        enteredAppearance.clear()
        enteredAccessibility.forEach { (view, state) -> view.importantForAccessibility = state }
        enteredAccessibility.clear()
        prefixInput?.requestFocus()
        prefixInput?.post { if (!closed) activity.getSystemService(InputMethodManager::class.java)?.showSoftInput(prefixInput, InputMethodManager.SHOW_IMPLICIT) }
    }

    private fun renderInput() {
        restoreProgress = mountBackupProgressBar(NativeSetupProgress.backupFraction(session.selectedCount))
        addRestoreHeader()
        if (session.readyForConfirmation) {
            renderCompletedRestore()
            return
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
            hint = resources.nativeFormat(R.string.native_recovery_word_placeholder, 1)
            textSize = 24f
            gravity = Gravity.CENTER
            typeface = style.mono
            bindAppearance {
                setTextColor(heading)
                setHintTextColor(if (dark) VaultFoundationTokens.Dark.inkTertiary else VaultFoundationTokens.Light.inkTertiary)
                textCursorDrawable = GradientDrawable().apply { setColor(heading); setSize(dp(2), dp(32)) }
            }
            minimumHeight = dp(44)
            background = GradientDrawable().apply {
                setColor(base); cornerRadius = dp(14).toFloat(); setStroke(dp(2), heading)
            }
            setPadding(dp(16), dp(8), dp(16), dp(8))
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
            letterSpacing = nativeLogicalTracking(context, -0.3f, textSize)
            background = null
            setPadding(0, dp(10), 0, dp(10))
            SensitiveAccessibility.protect(this) {
                resources.getString(R.string.native_recovery_word_input)
            }
            emptyDelete = { previousRestoreWord() }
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
        val next = button(resources.getString(R.string.native_recovery_continue), true) {
            acceptTypedWord(prefixInput?.text?.toString().orEmpty())
        }.apply {
            id = R.id.vault_native_recovery_primary
            minHeight = dp(54)
        }
        primary = next
        pinPrimary(next)
        addRestoreNavigation()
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
            minimumHeight = dp(68)
            isSaveEnabled = false
            setPadding(dp(20), dp(6), dp(18), dp(6))
            background = GradientDrawable().apply {
                setColor(android.graphics.Color.TRANSPARENT)
                cornerRadius = dp(20).toFloat()
            }
            wordInputNumber = NativeVizorText(context, 18f, 22f).apply {
                typeface = Typeface.create("sans-serif", Typeface.BOLD); fontFeatureSettings = "tnum"; setLogicalTracking(-0.41f)
                minWidth = dp(30); bindAppearanceText {
                    if (dark) VaultFoundationTokens.Dark.inkTertiary else VaultFoundationTokens.Light.inkTertiary
                }
                importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
            }.also { addView(it, LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply { marginEnd = dp(8) }) }
            addView(input, LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
        }.also { row ->
            wordStack = FrameLayout(context).apply {
                isSaveEnabled = false
                for (depth in 3 downTo 0) addView(View(context).apply {
                    tag = 100 + depth
                    bindAppearance {
                        background = GradientDrawable().apply {
                            setColor(android.animation.ArgbEvaluator().evaluate((depth / 2f).coerceIn(0f, 1f), base,
                                if (dark) VaultFoundationTokens.Dark.surfacePressed else VaultFoundationTokens.Light.surfacePressed) as Int)
                            cornerRadius = dp(20).toFloat()
                        }
                    }
                    importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
                    scaleX = 1 - depth * 0.05f
                    scaleY = scaleX
                    alpha = (3 - depth).coerceIn(0, 1).toFloat()
                }, LayoutParams(LayoutParams.MATCH_PARENT, dp(68)).apply {
                    topMargin = 0
                }).also { getChildAt(childCount - 1).translationY = dp(depth * 15).toFloat() }

                addView(row, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
                wordInputRing = View(context).apply {
                    bindAppearance {
                        background = GradientDrawable().apply { cornerRadius = dp(20).toFloat(); setStroke(dp(3), heading) }
                    }
                    importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
                    isClickable = false
                }.also { ring ->
                    addView(ring, LayoutParams(LayoutParams.MATCH_PARENT, dp(68)))
                    row.addOnLayoutChangeListener { _, _, top, _, bottom, _, _, _, _ ->
                        if (ring.layoutParams.height != bottom - top) {
                            ring.layoutParams.height = bottom - top; ring.requestLayout()
                            for (i in 0 until childCount) if ((getChildAt(i).tag as? Int) in 100..103) {
                                getChildAt(i).layoutParams.height = bottom - top; getChildAt(i).requestLayout()
                            }
                        }
                    }
                }
                minimumHeight = dp(98)
            }.also { stackPosition = session.selectedCount.toDouble(); stackVelocity = 0.0; column.addView(it, rowParams(44)) }
        }
    }

    private fun addRestoreHeader() {
        column.addView(NativeVizorText(context, VaultFoundationTokens.title, wholeWordFloorSp = 16f, trackingScalesWithText = usesNativeResultLayout).apply {
            id = R.id.vault_native_recovery_title
            setText(R.string.native_recovery_restore_phrase_title)
            bindAppearanceText { heading }
            gravity = Gravity.CENTER
            isAccessibilityHeading = true
            isSaveEnabled = false
        }, rowParams(16).apply {
            width = if (usesNativeResultLayout) minOf(dp(256), resources.displayMetrics.widthPixels - dp(32))
                else minOf(dp(300), resources.displayMetrics.widthPixels - dp(48))
            gravity = Gravity.CENTER_HORIZONTAL
        })
        column.addView(NativeVizorText(context, VaultFoundationTokens.body, trackingScalesWithText = usesNativeResultLayout).apply {
            setText(R.string.native_recovery_restore_phrase_instruction)
            bindAppearanceText { body }
            gravity = Gravity.CENTER
            isSaveEnabled = false
        }, rowParams(12))
    }

    private fun renderCompletedRestore() {
        val status = if (restoreError) R.string.native_recovery_invalid_phrase
            else R.string.native_recovery_all_words_entered
        val message = resources.getString(status)
        restoreProgress?.update(1f, message)
        column.addView(WordView(23), rowParams(20))
        column.addView(NativeVizorText(context, VaultFoundationTokens.callout, trackingScalesWithText = usesNativeResultLayout).apply {
            text = message
            bindAppearanceText { if (restoreError) style.error else body }
            gravity = Gravity.CENTER
            isSaveEnabled = false
            accessibilityLiveRegion = if (restoreError) ACCESSIBILITY_LIVE_REGION_ASSERTIVE
                else ACCESSIBILITY_LIVE_REGION_POLITE
        }, rowParams(12))
        val action = if (restoreError) R.string.native_recovery_start_over else R.string.native_recovery_continue
        pinPrimary(button(resources.getString(action), true) {
            mutate {
                if (restoreError) {
                    session.restartRestore()
                    restoreError = false
                    render()
                    scroll.scrollTo(0, 0)
                } else {
                    try {
                        session.beginConfirmation()
                    } catch (error: VaultFailure) {
                        if (error.code != VaultFailureCode.CORRUPT || !session.readyForConfirmation) throw error
                        restoreError = true
                        render()
                        return@mutate
                    }
                    protectVault()
                }
            }
        }.apply { id = R.id.vault_native_recovery_primary })
    }

    private fun recoveryInputError() = LinearLayout(context).apply {
        id = R.id.vault_native_recovery_input_error
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.TOP
        visibility = View.GONE
        isSaveEnabled = false
        addView(ImageView(context).apply {
            setImageResource(R.drawable.vault_icon_warning)
            bindAppearance { imageTintList = ColorStateList.valueOf(errorInk) }
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        }, LinearLayout.LayoutParams(dp(18), dp(18)).apply {
            topMargin = dp(2)
            marginEnd = dp(8)
        })
        addView(NativeVizorText(context, 16f, 24f).apply {
            text = resources.getString(R.string.native_recovery_input_error)
            typeface = regular
            bindAppearanceText { errorInk }
        }, LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
    }

    private fun updateEntryLayout() {
        val backupReveal = mode == AndroidRecoverySession.Mode.CREATE &&
            recoverySession?.phase == AndroidRecoverySession.Phase.REVEALING
        val available = (width - paddingLeft - paddingRight).coerceAtLeast(0)
        val columnParams = column.layoutParams as LayoutParams
        val columnWidth = if (backupReveal && available > 0) minOf(available, dp(568)) else LayoutParams.MATCH_PARENT
        if (columnParams.width != columnWidth || columnParams.gravity != Gravity.CENTER_HORIZONTAL) {
            columnParams.width = columnWidth
            columnParams.gravity = Gravity.CENTER_HORIZONTAL
            column.layoutParams = columnParams
        }
        primary?.let { action ->
            val actionParams = action.layoutParams as? LayoutParams
            if (backupReveal && available > 0 && actionParams != null) {
                val actionWidth = minOf((available - dp(48)).coerceAtLeast(0), dp(520))
                if (actionParams.width != actionWidth) {
                    actionParams.width = actionWidth
                    actionParams.gravity = Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL
                    actionParams.setMargins(0, dp(16), 0, dockBottomMargin())
                    action.layoutParams = actionParams
                }
            }
        }
        val params = scroll.layoutParams as LayoutParams
        val top = entryHeader?.height ?: 0
        val pinned = (0 until childCount).map { getChildAt(it) }.filterIsInstance<Button>().firstOrNull()
        val dockHeight = pinned?.let { it.height + dp(if (backupStatusPresentation) 4 else 16) + dockBottomMargin() } ?: 0
        val bottom = dockHeight
        if (params.topMargin != top || params.bottomMargin != bottom) {
            params.topMargin = top
            params.bottomMargin = bottom
            scroll.layoutParams = params
        }
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        updateEntryLayout()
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
                (wordInputRing?.background as? GradientDrawable)?.setStroke(dp(3), errorInk)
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
            performHapticFeedback(android.view.HapticFeedbackConstants.KEYBOARD_TAP)
            restoreError = false
            updatingPrefixInput = true
            prefixInput?.setText("")
            updatingPrefixInput = false
            refreshInput()
            animateWordAdvance()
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
        (wordInputRing?.background as? GradientDrawable)?.setStroke(dp(3), heading)
        if (session.readyForConfirmation) {
            render()
            scroll.scrollTo(0, 0)
            return
        }
        updateEntryLayout()
        previousWord?.visibility = if (session.selectedCount > 0) View.VISIBLE else View.INVISIBLE
        viewEntered?.visibility = if (session.selectedCount > 0) View.VISIBLE else View.INVISIBLE
        val position = checkNotNull(session.inputPosition())
        wordInputNumber?.text = (position + 1).toString()
        prefixInput?.hint = resources.nativeFormat(R.string.native_recovery_word_placeholder, position + 1)
        prefixInput?.stateDescription = resources.nativeFormat(R.string.native_recovery_word_position, position + 1)
        restoreProgress?.update(NativeSetupProgress.backupFraction(session.selectedCount),
            resources.nativeFormat(R.string.native_recovery_entry_progress, session.selectedCount, position + 1))
        prefixView?.requestLayout()
        prefixView?.invalidate()
        matches?.removeAllViews()
        suggestionAppearance.clear()
        val candidates = session.candidates().take(5)
        suggestionBar?.visibility = if (candidates.isNotEmpty()) View.VISIBLE else View.GONE
        primary?.visibility = if (candidates.isEmpty()) View.VISIBLE else View.INVISIBLE
        previousWord?.visibility = if (candidates.isEmpty() && session.selectedCount > 0) View.VISIBLE else View.INVISIBLE
        primary?.takeIf { it.parent === this }?.let { dock ->
            (dock.layoutParams as LayoutParams).leftMargin = dp(if (session.selectedCount > 0) 86 else 24)
            dock.requestLayout()
        }
        registeringSuggestions = true
        candidates.forEachIndexed { ordinal, index ->
            val suggestion = button(session.dictionary[index], false) {
                mutate {
                    session.select(index)
                    performHapticFeedback(android.view.HapticFeedbackConstants.KEYBOARD_TAP)
                    restoreError = false
                    updatingPrefixInput = true
                    prefixInput?.setText("")
                    updatingPrefixInput = false
                    refreshInput()
                    animateWordAdvance()

                }
            }.apply {
                typeface = medium
                val highlighted = candidates.size == 1
                bindSuggestionAppearance {
                    setTextColor(if (highlighted) buttonInk else heading)
                    background = nativeRecoveryControl(if (highlighted) buttonFill else base,
                        if (highlighted) buttonInk else heading, dp(NativeUiRadii.PILL).toFloat(), dp(2))
                }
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
        registeringSuggestions = false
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
        lateinit var overlay: WalletCredentialOverlay
        val attempt: (ByteArray, (Result<ByteArray?>) -> Unit) -> Unit = { credential, done ->
            done(Result.success(credential.copyOf()))
        }
        val completed: (Result<ByteArray?>) -> Unit = { result ->
            if(passcodeOverlay===overlay)passcodeOverlay=null
            val credential=result.getOrNull()
            if(closed){credential?.fill(0)}
            else if(credential!=null)accepted(credential)
            else if(session.phase==AndroidRecoverySession.Phase.READY_TO_PROTECT) {
                mutate {
                    session.returnToCompletedRestore()
                    render()
                    scroll.scrollTo(0, 0)
                }
            }
            else if(session.phase==AndroidRecoverySession.Phase.COMMITTING)
                finish(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
        }
        overlay = if (setupCredentialMethod == WalletCredentialMethod.PIN) WalletPasscodeOverlay(
            activity,WalletPasscodePurpose.SET,
            attempt,
            {done->done(Result.success(Unit))},
            completed) else WalletPasswordOverlay(activity, WalletPasscodePurpose.SET, attempt,
            { done -> done(Result.success(Unit)) }, completed)
        passcodeOverlay=overlay
        val root = (parent as? ViewGroup)?:throw VaultFailure(VaultFailureCode.INACTIVE)
        when (overlay) {
            is WalletPasscodeOverlay -> { overlay.present(root); feedback?.let(overlay::showFeedback) }
            is WalletPasswordOverlay -> { overlay.present(root); feedback?.let(overlay::showFeedback) }
        }
    }
    private fun presentSetupCredential(parent: ViewGroup, method: WalletCredentialMethod) {
        lateinit var credentialOverlay: WalletCredentialOverlay
        val attempt: (ByteArray, (Result<ByteArray?>) -> Unit) -> Unit = { credential, reply ->
            setupCheckPending = true
            cancelSetupCheck = coordinator.checkRecoveryPIN(profile, credential) { result ->
                setupCheckPending = false
                cancelSetupCheck = null
                setupAuthorization = result.getOrNull()
                if (closed) retirementAfterCheck?.invoke() else reply(result.map { ByteArray(0) })
            }.takeIf { setupCheckPending }
        }
        val completed: (Result<ByteArray?>) -> Unit = { result ->
            passcodeOverlay = null
            if (!closed) {
                if (result.isSuccess && setupAuthorization != null) {
                    if (wantsBiometrics) presentSetupBiometric() else continueAfterSetupLock()
                } else finish(Result.failure(result.exceptionOrNull() ?: VaultFailure(VaultFailureCode.STORAGE)))
            }
        }
        credentialOverlay = when (method) {
            WalletCredentialMethod.PIN -> WalletPasscodeOverlay(
            activity, WalletPasscodePurpose.SET,
            attempt, { done -> done(Result.success(Unit)) }, completed,
            showsSetupProgress = true,
            )
            WalletCredentialMethod.PASSWORD -> WalletPasswordOverlay(
                activity, WalletPasscodePurpose.SET, attempt,
                { done -> done(Result.success(Unit)) }, completed, showsSetupProgress = true)
        }
        passcodeOverlay = credentialOverlay
        when (credentialOverlay) {
            is WalletPasscodeOverlay -> credentialOverlay.present(parent)
            is WalletPasswordOverlay -> credentialOverlay.present(parent)
        }
    }

    private fun presentSetupBiometric() {
        // Consent was collected on the method page. Keep the same checked
        // credential, native owner, enrollment operation and durable binding.
        clearColumn()
        mountSetupProgressBar(NativeSetupProgress.Step.LOCK, SetupProgressModel.biometrics)
        var promptAvailability = AndroidVaultBiometrics.Availability.UNAVAILABLE
        biometricPrompt = AndroidVaultBiometrics.beginEnrollment(activity, setupCredentialMethod,
            setupPromptError = { code -> promptAvailability = AndroidVaultBiometrics.classifySetupPromptError(code) },
        ) { outcome, enrollment ->
            biometricPrompt = null
            if (closed) {
                if (outcome == AndroidVaultBiometrics.Outcome.STORAGE)
                    AndroidVaultStorageGate.process.block()
                closeBiometricEnrollment(enrollment)
                return@beginEnrollment
            }
            if (outcome == AndroidVaultBiometrics.Outcome.SUCCESS && enrollment != null) {
                if (!closeBiometricEnrollment(biometricEnrollment)) {
                    closeBiometricEnrollment(enrollment)
                    finish(failure(VaultFailureCode.STORAGE))
                    return@beginEnrollment
                }
                biometricEnrollment = enrollment
                continueAfterSetupLock()
            } else {
                if (!closeBiometricEnrollment(enrollment) ||
                    outcome == AndroidVaultBiometrics.Outcome.STORAGE ||
                    outcome == AndroidVaultBiometrics.Outcome.SUCCESS) {
                    finish(failure(VaultFailureCode.STORAGE))
                    return@beginEnrollment
                }
                wantsBiometrics = false
                setupBiometricNotice = resources.getString(
                    if (promptAvailability == AndroidVaultBiometrics.Availability.LOCKED_OUT)
                        R.string.native_biometric_locked_out_setup_later else R.string.native_biometric_setup_later)
                continueAfterSetupLock()
            }
        }
    }

    private fun continueAfterSetupLock() {
        try {
            recoverySession = newSession()
            render()
            if (session.phase == AndroidRecoverySession.Phase.REVEALING) {
                requestAccessibilityFocus(revealHeading, session.phase)
            }
        } catch (error: Exception) { finish(Result.failure(error)) }
    }

    private fun protectVault() {
        retainCommitSurface = primary != null && (session.quizVerified ||
            session.phase == AndroidRecoverySession.Phase.READY_TO_PROTECT)
        if (pinFirst) {
            val authorization = setupAuthorization ?: throw VaultFailure(VaultFailureCode.CANCELLED)
            val enrollment = biometricEnrollment
            biometricEnrollment = null
            try {
                submission.submit(ByteArray(0), authorization, enrollment) { finish(it) }
            } catch (failure: Exception) {
                if (!closeBiometricEnrollment(enrollment))
                    throw VaultFailure(VaultFailureCode.STORAGE)
                throw failure
            }
            if (!closed) render()
            return
        }
        collectPasscode {digits->
            try{submission.submit(digits){finish(it)}}finally{digits.fill(0)}
            if(!closed)render()
        }
    }

    private fun finish(result: Result<Unit>) {
        if (closed) return
        closed = true
        val prompt = biometricPrompt.also { biometricPrompt = null }
        val enrollment = biometricEnrollment.also { biometricEnrollment = null }
        val promptClean = runCatching { prompt?.close() }.isSuccess
        val enrollmentClean = closeBiometricEnrollment(enrollment)
        val biometricClean = promptClean && enrollmentClean
        val terminalResult = if (biometricClean) result else failure(VaultFailureCode.STORAGE)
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
            val committed = if (recoverySession != null) submission.terminalOutcome else null
            callback?.invoke(when {
                cleanup.isFailure || !biometricClean -> failure(VaultFailureCode.STORAGE)
                committed?.isSuccess == true -> committed
                (committed?.exceptionOrNull() as? VaultFailure)?.code == VaultFailureCode.STORAGE -> committed
                else -> terminalResult
            })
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

    private fun closeBiometricEnrollment(
        enrollment: AndroidVaultBiometrics.PendingEnrollment?,
    ): Boolean = try {
        enrollment?.close()
        true
    } catch (_: Exception) {
        AndroidVaultStorageGate.process.block()
        false
    }

    private fun mutate(body: () -> Unit) {
        if (closed) return
        try { session.requireLive(); body() }
        catch (error: VaultFailure) { finish(Result.failure(error)) }
        catch (_: Exception) { finish(failure(VaultFailureCode.NATIVE)) }
    }

    private fun clearColumn() {
        appearance.clear()
        enteredAppearance.clear()
        suggestionAppearance.clear()
        registeringSuggestions = false
        commitSpinner?.let(::removeView)
        commitSpinner = null
        commitSurfaceBusy = false
        retainCommitSurface = false
        isEnabled = true
        scroll.isEnabled = true
        content.isEnabled = true
        column.isEnabled = true
        val enteredAccessibilityToRestore = enteredAccessibility.toList()
        enteredAccessibility.clear()
        presentationGeneration++
        quizFeedback?.let(::removeCallbacks); quizFeedback = null; quizBusy = false
        quizShake?.cancel(); quizShake?.removeAllUpdateListeners(); quizShake = null
        restoreMotion?.removeAllListeners(); restoreMotion?.removeAllUpdateListeners(); restoreMotion?.cancel(); restoreMotion = null
        enteredWords?.let { it.removeAllViews(); removeView(it) }; enteredWords = null
        previousWord?.let(::removeView); previousWord = null; viewEntered = null; wordStack = null
        NativeEntryMotion.cancel(this)
        column.animate().cancel(); column.alpha = 1f; column.translationY = 0f
        imeVisible = false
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
        enteredAccessibilityToRestore.forEach { (view, state) -> view.importantForAccessibility = state }
        backupStatusPresentation = false
        if (usesNativeResultLayout) column.setPadding(dp(16), dp(20), dp(16), dp(32))
        else column.setPadding(dp(24), dp(20), dp(24), dp(24))
        column.gravity = Gravity.TOP
        (column.layoutParams as LayoutParams).height = LayoutParams.WRAP_CONTENT
        restoreProgress = null
        inputError = null
        prefixView = null
        departingWord?.let { (it.parent as? ViewGroup)?.removeView(it) }; departingWord = null
        wordInputRing = null; wordInputCard = null; wordInputNumber = null
        matches = null
        primary = null
        revealHeading = null
        revealRange = null
    }

    private class SecureRecoveryEditText(context: Context) : EditText(context) {
        var usesWordCard = false
        var emptyDelete: (() -> Unit)? = null
        override fun onCreateInputConnection(info: EditorInfo): android.view.inputmethod.InputConnection? {
            val connection = super.onCreateInputConnection(info) ?: return null
            return object : android.view.inputmethod.InputConnectionWrapper(connection, false) {
                override fun deleteSurroundingText(beforeLength: Int, afterLength: Int): Boolean {
                    if (beforeLength > 0 && text.isNullOrEmpty()) { emptyDelete?.invoke(); return true }
                    return super.deleteSurroundingText(beforeLength, afterLength)
                }
                override fun sendKeyEvent(event: android.view.KeyEvent): Boolean {
                    if (event.keyCode == android.view.KeyEvent.KEYCODE_DEL && text.isNullOrEmpty()) {
                        if (event.action == android.view.KeyEvent.ACTION_DOWN) emptyDelete?.invoke()
                        return true
                    }
                    return super.sendKeyEvent(event)
                }
            }
        }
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
        val label = if (bodyTitle) NativeVizorTitle(context, 28f, trackingScalesWithText = usesNativeResultLayout).apply {
            text = value; typeface = style.title; bindAppearanceText { heading }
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
        mountSetupProgressBar(NativeSetupProgress.Step.BACKUP, fraction)

    private fun mountSetupProgressBar(step: NativeSetupProgress.Step, fraction: Float): NativeSetupProgress {
        val progress = NativeSetupProgress(context, step)
        progress.update(fraction)
        val control = nativeSecretWordClose(activity, resources.getString(R.string.native_wallet_back), ground, heading) {
            if (!closed && !commitSurfaceBusy) close()
        }.apply {
            id = R.id.vault_native_recovery_close
            setImageResource(R.drawable.vault_icon_back)
            bindAppearance {
                imageTintList = ColorStateList.valueOf(heading)
                background = android.graphics.drawable.InsetDrawable(
                    nativeRecoveryControl(base, heading, dp(20).toFloat(), dp(2)),
                    dp(4), dp(5), dp(4), dp(5),
                )
                elevation = if (dark) 0f else dp(2).toFloat()
            }
            translationX = -dp(2).toFloat()
        }
        closeControl = control
        val bar = NativeRecoveryTitleBar(context, "", control, leading = true, progress = progress)
        entryHeader = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            addView(bar)
            addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> updateEntryLayout() }
        }.also { addView(it, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT, Gravity.TOP)) }
        return progress
    }

    private fun dockBottomMargin() = if (usesNativeResultLayout || imeVisible) dp(16) else maxOf(dp(16) - safeBottom, 0)

    private fun pinPrimary(control: Button) {
        primary = control
        addView(control, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT, Gravity.BOTTOM).apply {
            val side = dp(if (usesNativeResultLayout) 16 else 24)
            setMargins(side, dp(16), side, dockBottomMargin())
        })
        control.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> updateEntryLayout() }
    }

    private fun showCommitBusy() {
        updateKeepAwake()
        if (commitSurfaceBusy) return
        val action = checkNotNull(primary)
        // Keep the verified page mounted while native publication owns its
        // existing submission and cleanup fence. Only user input is blocked.
        commitSurfaceBusy = true
        val fill = action.background.current.mutate()
        val ink = action.currentTextColor
        fun disable(view: View) {
            if (view is NativeSecretWordCell) view.cover()
            view.isEnabled = false
            if (view is ViewGroup) repeat(view.childCount) { disable(view.getChildAt(it)) }
        }
        disable(this)
        action.background = fill
        action.setTextColor(ink)
        action.setPadding(dp(40), action.paddingTop, dp(12), action.paddingBottom)
        action.stateDescription = resources.getString(R.string.native_recovery_protecting_title)
        val spinner = ProgressBar(context, null, android.R.attr.progressBarStyleSmall).apply {
            isIndeterminate = true
            indeterminateTintList = ColorStateList.valueOf(ink)
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
            isSaveEnabled = false
        }
        commitSpinner = spinner
        addView(spinner, LayoutParams(dp(20), dp(20), Gravity.TOP or Gravity.LEFT))
        fun placeSpinner() {
            spinner.translationX = action.left + action.width / 2f -
                action.paint.measureText(action.text.toString()) / 2f - dp(14) - spinner.left
            spinner.translationY = action.top + (action.height - dp(20)) / 2f - spinner.top
        }
        action.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> placeSpinner() }
        spinner.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> placeSpinner() }
        placeSpinner()
        action.announceForAccessibility(action.stateDescription)
    }

    private fun renderStatus(
        title: String, message: String?, glyph: NativeVizorGlyph, ink: Int,
        backupPresentation: Boolean = false, backupProgress: Float? = null, committing: Boolean = false,
    ) {
        val separatesBadgeFromText = backupPresentation && !usesNativeResultLayout
        backupStatusPresentation = separatesBadgeFromText
        if (separatesBadgeFromText) column.setPadding(dp(24), 0, dp(24), 0)
        if (backupProgress != null) mountBackupProgressBar(backupProgress) else mountHeader(null)
        column.gravity = Gravity.CENTER
        (column.layoutParams as LayoutParams).height = LayoutParams.MATCH_PARENT
        val badgeSize = if (backupPresentation) 72 else 64
        val badge: View = if (committing) android.widget.ProgressBar(context).apply {
            isIndeterminate = true
            bindAppearance { indeterminateTintList = ColorStateList.valueOf(heading) }
        } else nativeVizorGlyph(context, glyph, ink, circled = !backupPresentation)
        if (!committing && !backupPresentation) (badge as ImageView).bindAppearance {
            imageTintList = ColorStateList.valueOf(heading)
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(base)
                setStroke(dp(1), style.raised)
            }
        }
        if (backupPresentation) {
            (badge as android.widget.ImageView).bindAppearance {
                if (glyph != NativeVizorGlyph.CHECK) imageTintList = ColorStateList.valueOf(
                    if (dark) VaultFoundationTokens.Dark.onWarn else VaultFoundationTokens.Light.onWarn)
                background = GradientDrawable().apply {
                    shape = GradientDrawable.OVAL
                    setColor(if (glyph == NativeVizorGlyph.CHECK) {
                        if (dark) VaultFoundationTokens.Dark.okSoft else VaultFoundationTokens.Light.okSoft
                    } else if (dark) VaultFoundationTokens.Dark.warn else VaultFoundationTokens.Light.warn)
                }
            }
            badge.setPadding(dp(18), dp(18), dp(18), dp(18))
        }
        column.addView(badge,
            LinearLayout.LayoutParams(dp(badgeSize), dp(badgeSize)).apply { gravity = Gravity.CENTER_HORIZONTAL })
        val headingView = if (backupPresentation || committing) {
            NativeVizorText(context, VaultFoundationTokens.title, wholeWordFloorSp = 16f, trackingScalesWithText = usesNativeResultLayout)
        } else {
            NativeVizorTitle(context, 28f, NativeVizorTitleRole.STATUS, trackingScalesWithText = usesNativeResultLayout).apply { typeface = style.title }
        }
        column.addView(headingView.apply {
            text = title; bindAppearanceText { heading }; gravity = Gravity.CENTER
            if (separatesBadgeFromText) (this as NativeVizorText).balancePublicCopy()
            isAccessibilityHeading = true; isSaveEnabled = false
            id = R.id.vault_native_recovery_title
        }, rowParams(20))
        message?.let {
            val detail = if (separatesBadgeFromText) NativeVizorText(context, 20f, 26f).apply {
                text = it; typeface = VaultFoundationTokens.word.typeface(); setLogicalTracking(-0.3f)
                bindAppearanceText { heading }; isSaveEnabled = false; balancePublicCopy()
            } else if (backupPresentation) NativeVizorText(context, VaultFoundationTokens.body).apply {
                text = it; bindAppearanceText { secondary }; isSaveEnabled = false
            } else text(it, 16f, regular, body, 0)
            column.addView(detail.apply {
                gravity = Gravity.CENTER; accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_POLITE
            }, rowParams(12))
        }
        if (separatesBadgeFromText) {
            val words = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL; isSaveEnabled = false }
            column.removeView(badge)
            column.removeView(headingView)
            words.addView(headingView, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
            if (column.childCount > 0) {
                val detail = column.getChildAt(0); column.removeView(detail)
                words.addView(detail, rowParams(20))
            }
            val stage = object : FrameLayout(context) {
                override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
                    val width = MeasureSpec.getSize(widthMeasureSpec)
                    words.measure(MeasureSpec.makeMeasureSpec(width, MeasureSpec.EXACTLY),
                        MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED))
                    badge.measure(MeasureSpec.makeMeasureSpec(dp(72), MeasureSpec.EXACTLY),
                        MeasureSpec.makeMeasureSpec(dp(72), MeasureSpec.EXACTLY))
                    setMeasuredDimension(width, maxOf(MeasureSpec.getSize(heightMeasureSpec), words.measuredHeight + dp(240)))
                }
                override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
                    val x = (width - dp(72)) / 2
                    badge.layout(x, dp(24), x + dp(72), dp(96))
                    val y = (height - words.measuredHeight) / 2
                    words.layout(0, y, width, y + words.measuredHeight)
                }
            }
            stage.addView(badge); stage.addView(words)
            column.addView(stage, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        }
    }

    private fun makeCloseControl(): ImageButton = nativeSecretWordClose(
        activity,
        resources.getString(R.string.native_cancel),
        ground,
        heading,
    ) {
        if (!closed && !commitSurfaceBusy) close()
    }.apply {
        id = R.id.vault_native_recovery_close
        bindAppearance {
            imageTintList = ColorStateList.valueOf(heading)
            background = nativeRecoveryControl(
                android.graphics.Color.TRANSPARENT,
                heading,
                dp(NativeUiRadii.PILL).toFloat(),
                dp(2),
            )
        }
    }

    private inner class WordView(
        private val position: Int,
        inPhraseCard: Boolean = false,
        readOnlyPhrase: Boolean = false,
        enteredReview: Boolean = false,
        restoreCard: Boolean = false,
    ) :
        NativeSecretWordCell(activity, position, if (inPhraseCard) medium else style.mono, base,
            if (inPhraseCard) style.phraseWord else heading, if (inPhraseCard) style.phraseNumber else secondary,
            inPhraseCard, readOnlyPhrase, enteredReview, restoreCard, alignsNumberToWord = usesNativeResultLayout,
            setupBackup = inPhraseCard && readOnlyPhrase) {
        override fun word(): String? = runCatching { session.wordIndex(position) }.getOrNull()?.let { session.dictionary[it] }
        override fun wordLabel(): String = resources.nativeFormat(
            R.string.native_recovery_word_number,
            position + 1,
        )
    }


    private fun text(value: String, size: Float, face: Typeface, ink: Int, top: Int) = NativeVizorText(context, size, if (size == 14f) 21f else if (size == 16f || size == 15f) 22f else size + 4f).apply {
        text = value
        typeface = face
        bindAppearanceText { body }
        setPadding(0, dp(top), 0, 0)
        isSaveEnabled = false
        setTextIsSelectable(false)
    }

    private fun heading(value: String) = NativeVizorTitle(context, 24f, trackingScalesWithText = usesNativeResultLayout).apply {
        text = value
        typeface = style.title
        bindAppearanceText { heading }
        isSaveEnabled = false
        isAccessibilityHeading = true
        gravity = Gravity.CENTER
    }

    private fun button(label: String, filled: Boolean, action: () -> Unit) = Button(context).apply {
        text = label
        textSize = if (usesNativeResultLayout) 16f else 17f
        typeface = if (usesNativeResultLayout) medium
            else if (filled) VaultFoundationTokens.headline.typeface() else VaultFoundationTokens.word.typeface()
        if (!usesNativeResultLayout) letterSpacing = nativeLogicalTracking(context, if (filled) -0.41f else -0.2f, textSize)
        isAllCaps = false
        (if (registeringSuggestions) suggestionAppearance else appearance).bind {
            if (filled) setTextColor(nativeVizorPrimaryText(context)) else setTextColor(heading)
            backgroundTintList = null
            background = if (filled) nativeVizorPrimaryBackground(context) else
                nativeRecoveryControl(ground, heading, dp(NativeUiRadii.PILL).toFloat(), dp(2))
        }
        stateListAnimator = null; elevation = 0f; translationZ = 0f
        minHeight = dp(if (filled) { if (usesNativeResultLayout) 56 else 54 } else 48)
        minimumWidth = 0
        gravity = Gravity.CENTER
        setPadding(dp(12), dp(12), dp(12), dp(12))
        isSaveEnabled = false
        filterTouchesWhenObscured = true
        setOnClickListener { if (!closed && !commitSurfaceBusy) action() }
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

    private fun <T : TextView> T.bindAppearanceText(color: () -> Int): T = apply {
        appearance.bind { setTextColor(color()) }
    }

    private fun <T : View> T.bindAppearance(update: T.() -> Unit): T = apply {
        appearance.bind { update() }
    }

    private fun <T : TextView> T.bindEnteredAppearanceText(color: () -> Int): T = apply {
        enteredAppearance.bind { setTextColor(color()) }
    }

    private fun <T : View> T.bindEnteredAppearance(update: T.() -> Unit): T = apply {
        enteredAppearance.bind { update() }
    }

    private fun <T : View> T.bindSuggestionAppearance(update: T.() -> Unit): T = apply {
        suggestionAppearance.bind { update() }
    }

    override fun refreshNativeAppearance() {
        setBackgroundColor(ground)
        refreshNativeVizorWindowStyle(this, activity)
        appearance.refresh()
        enteredAppearance.refresh()
        suggestionAppearance.refresh()
        primary?.let { action ->
            action.compoundDrawablesRelative[2]?.setTint(if (action.isEnabled) buttonInk else secondary)
            commitSpinner?.indeterminateTintList = ColorStateList.valueOf(action.currentTextColor)
        }
        invalidate()
    }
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
