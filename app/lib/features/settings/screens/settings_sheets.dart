part of 'settings_screen.dart';

extension _SettingsSheets on _SettingsScreenState {
  Future<void> _openSecurityLog() => _present<void>(_readSecurityLog);

  Future<void> _readSecurityLog() async {
    if (!controller.canReadSecurityLog) return;
    final epoch = controller.walletPresentationEpoch;
    try {
      final session = await WalletSelectionController.capture();
      if (!mounted ||
          epoch != controller.walletPresentationEpoch ||
          !controller.canReadSecurityLog) {
        return;
      }
      await _pushRoute(
        SecurityLogScreen(
          controller: controller,
          session: session,
          epoch: epoch,
          client: controller.securityLog,
        ),
      );
    } catch (_) {
      if (mounted &&
          epoch == controller.walletPresentationEpoch &&
          controller.canReadSecurityLog) {
        var retry = false;
        await _pushRoute(
          ListenableBuilder(
            listenable: controller,
            builder: (routeContext, _) =>
                epoch == controller.walletPresentationEpoch &&
                    controller.canReadSecurityLog
                ? SecurityLogFailure(
                    onClose: () => Navigator.of(routeContext).pop(),
                    onRetry: () {
                      retry = true;
                      Navigator.of(routeContext).pop();
                    },
                  )
                : const SizedBox.shrink(),
          ),
        );
        if (retry &&
            mounted &&
            epoch == controller.walletPresentationEpoch &&
            controller.canReadSecurityLog) {
          await _readSecurityLog();
        }
      }
    }
  }

  Future<void> _showPrivacyPolicy() => _present<void>(() async {
    await showVaultSheet<void>(
      context,
      retireOnExit: true,
      builder: (sheetContext, close) => VaultSheetContents(
        title: l10n.privacyPolicy,
        onClose: close,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(l10n.scanWithAnotherDeviceToRead, textAlign: TextAlign.center),
            const SizedBox(height: 20),
            // Static QR for https://vizor.cash/privacy-policy, including the quiet zone.
            Image.asset(
              'assets/marks/privacy-policy.png',
              width: 222,
              height: 222,
              fit: BoxFit.contain,
              filterQuality: FilterQuality.none,
              semanticLabel: l10n.privacyPolicyQrCode,
            ),
            const SizedBox(height: 16),
            Text(
              'vizor.cash/privacy-policy',
              style: sheetContext.type.footnote.copyWith(
                color: sheetContext.colors.inkSecondary,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  });

  Future<void> _showTheme() => _present<void>(() async {
    await showVaultSheet<void>(
      context,
      builder: (sheetContext, close) => VaultSheetContents(
        title: l10n.theme,
        onClose: close,
        child: _ThemeChoices(
          preference: controller.appearance,
          onSelected: () {
            if (sheetContext.mounted) close?.call();
          },
        ),
      ),
    );
    if (mounted) _themeFocus.requestFocus();
  });

  Future<void> _showLanguage() => _present<void>(() async {
    await showLanguagePicker(context, controller.language);
    if (mounted) _languageFocus.requestFocus();
  });

  _ProfileSummary _currentProfile() {
    if (_retainingNetworkProfile) return _networkProfile!.profile;
    return controller.displayOwner.settingsProfile;
  }

  Future<T?> _showBoundSheet<T>({
    required String title,
    required WidgetBuilder content,
    bool retireOnExit = false,
  }) => _present<T>(() async {
    final token = controller.walletDisplayContextToken;
    final owner = controller;
    final navigator = Navigator.of(context);
    ModalRoute<T>? route;
    bool current() =>
        mounted &&
        identical(controller, owner) &&
        owner.isActive &&
        owner.stage == AppStage.shell &&
        owner.hasViewingContext &&
        token == owner.walletDisplayContextToken;
    void retire() {
      if (current()) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final shown = route;
        if (navigator.mounted && shown?.isActive == true && !current()) {
          navigator.removeRoute(shown!);
        }
      });
    }

    owner.addListener(retire);
    try {
      return await showVaultDetailsSheet<T>(
        context,
        title: title,
        retireOnExit: retireOnExit,
        child: Builder(
          builder: (sheetContext) {
            route = ModalRoute.of<T>(sheetContext);
            if (!current()) retire();
            return content(sheetContext);
          },
        ),
      );
    } finally {
      owner.removeListener(retire);
    }
  });

  Future<void> _showUnavailable() => _showBoundSheet<void>(
    title: l10n.notAvailableInThisVault,
    content: (sheetContext) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.thisOptionCantBeUsedIn,
          style: context.type.callout.copyWith(
            color: context.colors.inkSecondary,
          ),
        ),
        const SizedBox(height: 16),
        VaultButton(
          label: l10n.done,
          onPressed: () => Navigator.of(sheetContext).pop(),
        ),
      ],
    ),
  );

  Future<void> _confirmReturn() async {
    final token = controller.walletDisplayContextToken;
    final name = controller.returnVaultName;
    final confirmed = await _showBoundSheet<bool>(
      title: name == null || name.isEmpty
          ? l10n.returnToBaseVault
          : l10n.returnToVault(name),
      retireOnExit: true,
      content: (sheetContext) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.thisPassphraseAccountWillLockYou,
            style: sheetContext.type.callout.copyWith(
              color: sheetContext.colors.inkSecondary,
            ),
          ),
          const SizedBox(height: 16),
          VaultButton(
            label: l10n.returnAction,
            onPressed: () => Navigator.of(sheetContext).pop(true),
          ),
          const SizedBox(height: 8),
          VaultButton.secondary(
            label: l10n.cancel,
            onPressed: () => Navigator.of(sheetContext).pop(false),
          ),
        ],
      ),
    );
    if (mounted &&
        confirmed == true &&
        token == controller.walletDisplayContextToken) {
      await controller.closePassphraseWallet();
    }
  }

  Future<void> _showConnectionWarning() async {
    if (!mounted ||
        controller.busy ||
        !controller.homeConnectionBlocked ||
        _connectionWarning != null) {
      return;
    }
    final presentation = HomeConnectionWarningPresentation();
    _connectionWarning = presentation;
    try {
      await showHomeConnectionWarning(
        context,
        controller,
        presentation: presentation,
      );
    } finally {
      if (identical(_connectionWarning, presentation)) {
        _connectionWarning = null;
      }
    }
  }
}
