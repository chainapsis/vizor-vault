part of 'product_shell.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.controller,
    this.connectionState,
    this.firstRun = false,
    this.onDismissIntroduction,
  });
  final bool firstRun;
  final VoidCallback? onDismissIntroduction;
  final AppController controller;
  final ConnectionStateController? connectionState;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeAttentionRoutes {
  ModalRoute<dynamic>? attention;
  ModalRoute<dynamic>? support;
}

class _HomeScreenState extends State<HomeScreen> {
  AppController get controller => widget.controller;
  ConnectionStateController? get connectionState => widget.connectionState;
  Widget? _homePaint;
  bool _hasDesignHome = false;
  bool? _animateHomeEntrance;
  bool _attentionScheduled = false;
  bool _attentionShowing = false;
  int _attentionGeneration = 0;
  _HomeAttentionRoutes? _attentionRoutes;
  HomeConnectionWarningPresentation? _connectionWarning;

  @override
  void initState() {
    super.initState();
    controller.addListener(_retireAttentionIfOutsideHome);
  }

  @override
  void didUpdateWidget(covariant HomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, controller)) {
      oldWidget.controller.removeListener(_retireAttentionIfOutsideHome);
      _retireAttention();
      _connectionWarning?.retire();
      controller.addListener(_retireAttentionIfOutsideHome);
    }
  }

  void _retireAttentionIfOutsideHome() {
    if (controller.pendingHomeAttention != null ||
        controller.stage != AppStage.shell ||
        controller.section != AppSection.home ||
        !controller.hasLockedVault) {
      _connectionWarning?.retire();
    }
    if (_attentionShowing &&
        (controller.stage != AppStage.shell ||
            controller.section != AppSection.home ||
            !controller.hasLockedVault)) {
      _retireAttention();
    }
  }

  void _retireAttention() {
    ++_attentionGeneration;
    final presentation = _attentionRoutes;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // The push can precede the sheet builder. Resolve only this retired
      // presentation's routes after that builder, never a successor's routes.
      for (final route in [presentation?.support, presentation?.attention]) {
        final navigator = route?.navigator;
        if (route != null && route.isActive && navigator?.mounted == true) {
          navigator!.removeRoute(route);
        }
      }
    });
  }

  @override
  void dispose() {
    controller.removeListener(_retireAttentionIfOutsideHome);
    _retireAttention();
    _connectionWarning?.retire();
    super.dispose();
  }

  Future<void> _backgroundHome() async {
    if (defaultTargetPlatform != TargetPlatform.android ||
        !controller.isActive ||
        controller.stage != AppStage.shell ||
        controller.section != AppSection.home ||
        controller.busy ||
        !controller.hasViewingContext ||
        controller.homeAccessUnavailable ||
        controller.passphraseAccounts.presented ||
        controller.setupFlow.active ||
        controller.pendingHomeAttention != null ||
        _attentionShowing ||
        _connectionWarning != null ||
        ModalRoute.isCurrentOf(context) != true ||
        View.of(context).viewInsets.bottom > 0 ||
        PlatformPrivacyEventClient.instance.hasCameraPermissionTicket) {
      return;
    }
    try {
      await PlatformHomePresentationClient.instance.backgroundHome();
    } on PlatformException {
      // Leave the task intact if Android cannot background it.
    } on MissingPluginException {
      // The host detached before dispatch.
    }
  }

  Future<void> _showConnectionWarning() async {
    final connections = controller.connections;
    if (connections == null ||
        _connectionWarning != null ||
        controller.pendingHomeAttention != null ||
        _attentionShowing ||
        controller.stage != AppStage.shell ||
        controller.section != AppSection.home) {
      return;
    }
    late final HomeConnectionWarningPresentation presentation;
    presentation = HomeConnectionWarningPresentation(
      onCurrentUiChanged: (_) {
        if (mounted && identical(_connectionWarning, presentation)) {
          setState(() {});
        }
      },
    );
    presentation.showCurrentUi(
      homeConnectionWarningNeedsCurrentUi(connections.observation) ||
          connections.settingsFailure != null,
    );
    setState(() => _connectionWarning = presentation);
    try {
      await showHomeConnectionWarning(
        context,
        controller,
        presentation: presentation,
      );
    } finally {
      if (identical(_connectionWarning, presentation)) {
        if (mounted) {
          setState(() => _connectionWarning = null);
        } else {
          _connectionWarning = null;
        }
      }
      if (mounted) _scheduleAttention(controller.pendingHomeAttention);
    }
  }

  void _scheduleAttention(HomeAttention? attention) {
    if (attention == null ||
        _attentionScheduled ||
        _attentionShowing ||
        controller.busy ||
        controller.stage != AppStage.shell ||
        controller.section != AppSection.home ||
        ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    _attentionScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _attentionScheduled = false;
      if (!mounted ||
          controller.busy ||
          controller.stage != AppStage.shell ||
          controller.section != AppSection.home ||
          ModalRoute.of(context)?.isCurrent == false ||
          !identical(
            controller.pendingHomeAttention?.occurrence,
            attention.occurrence,
          )) {
        return;
      }
      unawaited(_showAttention(attention));
    });
  }

  Future<void> _showAttention(HomeAttention attention) async {
    final epoch = controller.walletPresentationEpoch;
    final generation = _attentionGeneration;
    final routes = _HomeAttentionRoutes();
    _attentionRoutes = routes;
    setState(() => _attentionShowing = true);
    var exposure = false;
    RefusalAction? nextAction;
    final scanPurpose = controller.unified.purpose;
    // Read on every build, so an open page follows a language change.
    String message() => attention.appMessage != null
        ? AppCopy.message(attention.appMessage!)
        : controllerMessageText(attention.controllerMessage!);
    final requests = controller.requests;
    final beforeApproval =
        requests.approvalAttempt == 0 && !requests.hasUnconfirmedResponse;
    final walletName = controller.homeWalletName;
    final ios = Theme.of(context).platform == TargetPlatform.iOS;
    RequestRefusalPresentation? readRefusal() =>
        beforeApproval && attention.kind == HomeAttentionKind.scanFailure
        ? requestRefusalPresentation(
            attention.controllerMessage,
            walletName: walletName,
            walletNetwork: kSignerNetwork,
            ios: ios,
          )
        : null;
    final refusal = readRefusal();
    try {
      if (refusal != null) {
        final navigator = Navigator.of(context);
        late final PageRouteBuilder<void> route;
        void close() {
          if (route.isCurrent) navigator.pop();
        }

        void act() {
          if (nextAction != null || !route.isCurrent) return;
          nextAction = refusal.action;
          close();
        }

        route = PageRouteBuilder<void>(
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (pageContext, _, _) => RequestRefusalPage(
            presentation: readRefusal()!,
            detail: readRefusal()!.detail ?? message(),
            close: close,
            exitIdentifier: VaultSemanticIds.actionCloseRequest,
            onPrimary: switch (refusal.action) {
              RefusalAction.update || null => null,
              _ => act,
            },
            onUpdate: () {
              if (!route.isCurrent) return;
              late final PageRouteBuilder<void> guide;
              guide = PageRouteBuilder<void>(
                transitionDuration: Duration.zero,
                reverseTransitionDuration: Duration.zero,
                pageBuilder: (_, _, _) => OfflineUpdateScreen(
                  handlesSystemBack: true,
                  onDone: () {
                    if (guide.isCurrent) navigator.pop();
                  },
                ),
              );
              routes.support = guide;
              unawaited(navigator.push(guide));
            },
          ),
        );
        routes.attention = route;
        await navigator.push(route);
      } else {
        await showVaultSheet<void>(
          context,
          builder: (sheetContext, onClose) {
            routes.attention = ModalRoute.of(sheetContext);
            return VaultResult(
              variant: VaultResultVariant.notice,
              title: ShellCopy.notice,
              detail: message(),
              onClose: onClose,
              supplement: Column(
                key: const ValueKey('home-attention-sheet'),
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (attention.appMessage ==
                      AppMessage.recoveryScreenshotExposure)
                    _HomeGuidanceAction(
                      label: ScreenCopy.recoveryWordsMayBeExposed,
                      identifier: VaultSemanticIds.recoveryExposure,
                      onTap: () {
                        if (exposure) return;
                        exposure = true;
                        onClose?.call();
                      },
                    ),
                  if (attention.supportCode case final code?
                      when attention.controllerMessage?.code !=
                          ControllerMessageCode.unifiedScanSigningRequest)
                    VaultSupportDetails(
                      details: Text(ShellCopy.supportCode(code)),
                    ),
                ],
              ),
            );
          },
        );
      }
      // A route retired by lock/background or wallet replacement is not an ACK.
      if (!mounted ||
          generation != _attentionGeneration ||
          controller.busy ||
          controller.walletPresentationEpoch != epoch ||
          controller.stage != AppStage.shell ||
          controller.section != AppSection.home) {
        return;
      }
      if (exposure) {
        controller.openRecoveryGuide(topic: RecoveryTopic.phraseExposure);
        if (controller.stage != AppStage.recoveryGuide ||
            controller.recoveryTopic != RecoveryTopic.phraseExposure) {
          return;
        }
      }
      final sameAttention = identical(
        controller.pendingHomeAttention?.occurrence,
        attention.occurrence,
      );
      controller.acknowledgeHomeAttention(attention);
      if (!sameAttention) return;
      switch (nextAction) {
        case RefusalAction.scanAgain:
          unawaited(controller.openUnifiedScan(purpose: scanPurpose));
        case RefusalAction.settings:
          unawaited(controller.openSettings());
        case RefusalAction.update || null:
          break;
      }
    } finally {
      if (identical(_attentionRoutes, routes)) _attentionRoutes = null;
      if (mounted) setState(() => _attentionShowing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final home = ListenableBuilder(
      listenable: Listenable.merge([
        controller,
        connectionState,
        if (connectionState != controller.connections) controller.connections,
      ]),
      builder: (context, _) {
        // Reparent the same ordinary Home under the noninteractive scan layer.
        // A transient scan owner must not dim it, add a busy notice or move its
        // scroll position. Nothing here retains a private route or camera.
        final scannerOwnsForeground =
            controller.stage == AppStage.unifiedScan ||
            controller.stage == AppStage.requestReview;
        if (_homePaint != null && scannerOwnsForeground) {
          return HomeVisibility(active: false, child: _homePaint!);
        }
        if (!controller.hasLockedVault) {
          return SafeArea(
            child: VaultPage(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    ShellCopy.noWalletOnThisPhone,
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    ShellCopy.createAWalletOrRestoreYourRecoveryWordsToStart,
                  ),
                  const SizedBox(height: 16),
                  VaultButton(
                    label: ShellCopy.setUpAWallet,
                    onPressed: controller.busy ? null : controller.goBack,
                  ),
                ],
              ),
            ),
          );
        }
        final attention = controller.pendingHomeAttention;
        _scheduleAttention(attention);
        final connectionBlocked = controller.homeConnectionBlocked;
        final controlsAvailable =
            attention == null &&
            !_attentionShowing &&
            !controller.busy &&
            !controller.homeAccessUnavailable &&
            controller.hasViewingContext;
        final enabled = !connectionBlocked && controlsAvailable;
        final showsWarning =
            controller.hasConnectionWarning &&
            !controller.homeAccessUnavailable;
        final animateEntrance = _animateHomeEntrance ??= !scannerOwnsForeground;
        final scrollKey = PageStorageKey((
          'home-scroll',
          controller.walletPresentationEpoch,
        ));
        final name = controller.homeAccessUnavailable
            ? AppCopy.walletUnavailable
            : controller.homeWalletName;
        final avatar = controller.homeAvatarReady
            ? AccountAvatarImage(avatar: controller.homeAvatar, size: 40)
            : const SizedBox.shrink();
        final VoidCallback? onSettings =
            controller.busy || _attentionShowing || attention != null
            ? null
            : () => unawaited(controller.openSettings());
        final VoidCallback? warning = showsWarning
            ? () => unawaited(_showConnectionWarning())
            : null;
        final VoidCallback? onConnect = controlsAvailable
            ? connectionBlocked
                  ? warning
                  : controller.openAccountReveal
            : null;
        final VoidCallback? onAddress = controlsAvailable
            ? connectionBlocked
                  ? warning
                  : controller.openReceiveAddress
            : null;
        final currentUi = controller.homeAccessUnavailable;
        if (!currentUi) _hasDesignHome = true;
        _homePaint = Stack(
          fit: StackFit.expand,
          children: [
            if (_hasDesignHome)
              Offstage(
                offstage: currentUi,
                child: ExcludeFocus(
                  excluding: currentUi,
                  child: TickerMode(
                    enabled: !currentUi,
                    child: HomeContent(
                      firstRun: widget.firstRun,
                      onArrivalComplete: widget.onDismissIntroduction,
                      isTestnet: kSignerNetwork == 'testnet',
                      animateEntrance: animateEntrance,
                      scrollStorageKey: scrollKey,
                      name: name,
                      avatar: avatar,
                      onSettings: onSettings,
                      onHomeBack: _backgroundHome,
                      onConnect: onConnect,
                      onAddress: onAddress,
                      onScan: enabled ? controller.openUnifiedScan : null,
                      warning: warning,
                      admittedWithRisk: showsWarning && !connectionBlocked,
                      scanBusy: controller.busy && !scannerOwnsForeground,
                    ),
                  ),
                ),
              ),
            if (currentUi)
              HomeStatusContent(
                name: name,
                avatar: avatar,
                onSettings: onSettings,
                onScan: enabled ? controller.openUnifiedScan : null,
                onConnect: onConnect,
                onAddress: onAddress,
                animateEntrance: animateEntrance,
                scanBusy: controller.busy && !scannerOwnsForeground,
                scrollStorageKey: PageStorageKey((
                  'home-status-scroll',
                  controller.walletPresentationEpoch,
                )),
                isTestnet: kSignerNetwork == 'testnet',
                unavailable: controller.homeAccessUnavailable
                    ? HomeAccessPanel(
                        title: ShellCopy.checkThisWallet,
                        message: [
                          ShellCopy.checkThisWalletBeforeContinuing,
                          ?ShellCopy.homeNotice(
                            null,
                            controller.recoveryMessage,
                          ),
                        ].join('\n'),
                        action: _CheckWalletButton(controller: controller),
                      )
                    : null,
              ),
          ],
        );
        return HomeVisibility(
          active:
              controller.stage == AppStage.shell &&
              controller.section == AppSection.home &&
              attention == null &&
              !_attentionShowing &&
              !controller.busy &&
              !controller.homeAccessUnavailable,
          child: _homePaint!,
        );
      },
    );
    return VaultTaskFrame(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      // Fit Scan below the shortest lock slot. Home scrolls the shortcuts.
      minimum: const Size(243, 160 + 36 + VaultSizing.primaryAction),
      child: Semantics(
        identifier: VaultSemanticIds.screenHome,
        container: true,
        child: home,
      ),
    );
  }
}

class _HomeGuidanceAction extends StatelessWidget {
  const _HomeGuidanceAction({
    required this.label,
    required this.identifier,
    required this.onTap,
  });
  final String label, identifier;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Semantics(
    identifier: identifier,
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            children: [
              Expanded(child: Text(label)),
              VaultIcon(
                VaultGlyph.chevronRight,
                size: 16,
                color: VaultColors.light.inkTertiary,
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _CheckWalletButton extends StatefulWidget {
  const _CheckWalletButton({required this.controller});
  final AppController controller;
  @override
  State<_CheckWalletButton> createState() => _CheckWalletButtonState();
}

class _CheckWalletButtonState extends State<_CheckWalletButton> {
  bool _checking = false;

  Future<void> _check() async {
    if (_checking || widget.controller.busy) return;
    setState(() => _checking = true);
    try {
      await widget.controller.refreshInventory();
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final loading = _checking || widget.controller.inventoryBusy;
    return VaultButton(
      label: loading ? '${ShellCopy.checkWallet}…' : ShellCopy.checkWallet,
      identifier: VaultSemanticIds.settingsRecheck,
      busy: loading,
      onPressed: loading || widget.controller.busy ? null : _check,
    );
  }
}
