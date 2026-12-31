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
      builder: (sheetContext, close) => VaultSheetContents(
        title: 'Privacy Policy',
        onClose: close,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Scan with another device to read the privacy policy.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            // Static QR for https://vizor.cash/privacy-policy, including the quiet zone.
            Image.asset(
              'assets/marks/privacy-policy.png',
              width: 222,
              height: 222,
              fit: BoxFit.contain,
              filterQuality: FilterQuality.none,
              semanticLabel: 'Privacy policy QR code',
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

  Future<void> _showAutoLock() => _present<void>(() async {
    final owner = controller;
    unawaited(owner.autoLock.load());
    await showVaultSheet<void>(
      context,
      dismissalListenable: owner,
      canDismiss: () => !owner.autoLock.busy,
      builder: (sheetContext, close) => VaultSheetContents(
        title: 'Auto-lock',
        onClose: close,
        child: _AutoLockSettingsSheet(
          controller: owner,
          onSelected: () {
            if (sheetContext.mounted) close?.call();
          },
        ),
      ),
    );
    if (mounted) _autoLockFocus.requestFocus();
  });

  Future<void> _showTheme() => _present<void>(() async {
    await showVaultSheet<void>(
      context,
      builder: (sheetContext, close) => VaultSheetContents(
        title: 'Theme',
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

  _ProfileSummary _currentProfile() {
    if (_retainingNetworkProfile) return _networkProfile!.profile;
    final profile = controller.displayOwner.settingsProfile;
    // Removal invalidates the editable name. Match the confirmation's
    // display name in its back preview so a wrapped retry notice cannot
    // shift the scrolled list before the live Settings page takes over.
    if (widget.preview &&
        controller.stage == AppStage.retirement &&
        profile.nameIsNotice &&
        controller.isActive &&
        controller.hasLockedVault &&
        controller.homeWalletName.isNotEmpty) {
      return (
        name: controller.homeWalletName,
        detail: profile.detail,
        avatar: profile.avatar,
        nameIsNotice: false,
      );
    }
    return profile;
  }

  Future<T?> _showBoundSheet<T>({
    required String title,
    required WidgetBuilder content,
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
      final result = await showVaultDetailsSheet<T>(
        context,
        title: title,
        child: Builder(
          builder: (sheetContext) {
            route = ModalRoute.of<T>(sheetContext);
            if (!current()) retire();
            return content(sheetContext);
          },
        ),
      );
      // Switching wallets can replace the navigator containing this sheet.
      await route?.completed;
      return result;
    } finally {
      owner.removeListener(retire);
    }
  });

  Future<void> _showUnavailable() => _showBoundSheet<void>(
    title: 'Not available in this vault',
    content: (sheetContext) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          "This option can't be used in the current vault.",
          style: context.type.callout.copyWith(
            color: context.colors.inkSecondary,
          ),
        ),
        const SizedBox(height: 16),
        VaultButton(
          label: 'Done',
          onPressed: () => Navigator.of(sheetContext).pop(),
        ),
      ],
    ),
  );

  Future<void> _confirmReturn() async {
    final owner = controller;
    final token = owner.walletDisplayContextToken;
    final name = owner.returnVaultName;
    final baseName = name == null || name.isEmpty ? 'Vault' : name;
    var confirmed = false;
    await _showBoundSheet<void>(
      title: 'Return to $baseName?',
      content: (sheetContext) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'This passphrase account will lock. You can unlock it again anytime.',
            style: sheetContext.type.callout.copyWith(
              color: sheetContext.colors.inkSecondary,
            ),
          ),
          const SizedBox(height: 16),
          // The close refuses to start while other work is pending. Keep the
          // question open then, instead of dismissing it without returning.
          ListenableBuilder(
            listenable: owner,
            builder: (_, _) => VaultButton(
              label: 'Return',
              // The accepted close is busy too. Do not dim its own exit.
              onPressed:
                  !confirmed &&
                      (!owner.canManagePassphraseWallet ||
                          !owner.hasPassphraseWallet)
                  ? null
                  : () {
                      if (confirmed ||
                          !mounted ||
                          !identical(owner, controller) ||
                          token != owner.walletDisplayContextToken ||
                          ModalRoute.isCurrentOf(sheetContext) != true ||
                          !owner.canManagePassphraseWallet ||
                          !owner.hasPassphraseWallet) {
                        return;
                      }
                      confirmed = true;
                      Navigator.of(sheetContext).pop();
                      unawaited(owner.closePassphraseWallet());
                    },
            ),
          ),
          const SizedBox(height: 8),
          VaultButton.secondary(
            label: 'Cancel',
            onPressed: () => Navigator.of(sheetContext).pop(),
          ),
        ],
      ),
    );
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
