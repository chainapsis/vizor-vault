part of 'settings_screen.dart';

enum _UnlockSettingsReadState { loading, available, failed }

class _UnlockMethodSettings extends StatefulWidget {
  const _UnlockMethodSettings({
    required this.controller,
    required this.initialReadFailed,
    this.initial,
  });

  final AppController controller;
  final VaultUnlockSettings? initial;
  final bool initialReadFailed;

  @override
  State<_UnlockMethodSettings> createState() => _UnlockMethodSettingsState();
}

class _UnlockMethodSettingsState extends State<_UnlockMethodSettings> {
  late final int _epoch = widget.controller.walletPresentationEpoch;
  late VaultUnlockSettings? _settings = widget.initial;
  late _UnlockSettingsReadState _readState = widget.initial != null
      ? _UnlockSettingsReadState.available
      : widget.initialReadFailed
      ? _UnlockSettingsReadState.failed
      : _UnlockSettingsReadState.loading;
  bool _reading = false;
  bool _readAgain = false;
  bool _applying = false;
  bool _applyingInactive = false;
  Completer<void>? _readFinished;
  Completer<void>? _readResume;
  int _readGeneration = 0;

  bool get _current =>
      mounted &&
      _epoch == widget.controller.walletPresentationEpoch &&
      widget.controller.stage == AppStage.shell &&
      widget.controller.section == AppSection.settings &&
      !widget.controller.hasPassphraseWallet;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_controllerChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_current) unawaited(_refresh());
    });
  }

  void _controllerChanged() {
    if (_applying && !widget.controller.isActive) _applyingInactive = true;
    // Even a completed native OS prompt can precede Flutter's focus return.
    // A read interrupted by inactivity needs a fresh authoritative observation.
    if (_reading && !widget.controller.isActive) _readAgain = true;
    if (!_current || widget.controller.isActive) {
      final resume = _readResume;
      _readResume = null;
      resume?.complete();
    }
  }

  Future<bool> _waitForActiveRead() async {
    while (_current && !widget.controller.isActive) {
      await (_readResume ??= Completer<void>()).future;
    }
    return _current;
  }

  @override
  void dispose() {
    widget.controller.removeListener(_controllerChanged);
    final resume = _readResume;
    _readResume = null;
    resume?.complete();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_reading) {
      _readAgain = true;
      // A mutation may overlap an earlier metadata read. Keep its input fence
      // until that read and the queued authoritative refresh both finish.
      await _readFinished!.future;
      return;
    }
    _reading = true;
    final finished = _readFinished = Completer<void>();
    try {
      do {
        // Inactive admission is "not yet", not a failed native read. The
        // applying fence remains until this exact page can observe readback.
        if (!await _waitForActiveRead()) return;
        final generation = _readGeneration;
        _readAgain = false;
        if (_readState == _UnlockSettingsReadState.failed && mounted) {
          setState(() => _readState = _UnlockSettingsReadState.loading);
        }
        VaultUnlockSettings? settings;
        try {
          settings = await widget.controller.readVaultUnlockSettings();
        } catch (_) {
          settings = null;
        }
        if (!_readAgain && generation == _readGeneration && _current) {
          setState(() {
            _settings = settings;
            _readState = settings == null
                ? _UnlockSettingsReadState.failed
                : _UnlockSettingsReadState.available;
          });
        }
      } while (_readAgain && _current);
    } finally {
      _reading = false;
      _readFinished = null;
      finished.complete();
    }
  }

  Future<void> _apply(Future<void> Function(Future<void>) action) async {
    if (_applying || !widget.controller.canManageWalletSecurity) {
      return;
    }
    setState(() {
      // An earlier read can return a rejected old native revision while the
      // OS action is pending. Keep the known row until the fresh readback.
      ++_readGeneration;
      _applying = true;
      _applyingInactive = false;
    });
    final presentation = Completer<void>();
    try {
      await action(presentation.future);
      if (mounted) await _refresh();
    } finally {
      if (mounted) setState(() => _applying = false);
      presentation.complete();
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final controller = widget.controller;
      if (_applying && _applyingInactive) {
        return const WalletEntryPublicScreen(
          state: WalletEntryPublicState.waiting,
        );
      }
      final settings = _epoch == controller.walletPresentationEpoch
          ? _settings
          : null;
      final readState = _epoch == controller.walletPresentationEpoch
          ? _readState
          : _UnlockSettingsReadState.loading;
      final fenced = _applying || controller.busy;
      final active =
          settings != null && !fenced && controller.canManageWalletSecurity;
      final page = StepScaffold(
        title: 'Unlock method',
        backFenced: fenced,
        onBack: () {
          if (!_applying && !controller.busy) {
            Navigator.of(context).pop();
          }
        },
        content: [
          _Section(
            label: 'This vault',
            children: [
              _Row(
                icon: settings == null
                    ? VaultIcons.lock
                    : settings.usesPassword
                    ? VaultIcons.password
                    : VaultIcons.pin,
                iconColor: settings == null
                    ? context.colors.inkSecondary
                    : null,
                titleColor: settings == null
                    ? context.colors.inkSecondary
                    : null,
                chevron: settings != null,
                title: switch (settings?.usesPassword) {
                  true => 'Change password',
                  false => 'Change PIN',
                  null => ShellCopy.changePasscode,
                },
                value: settings?.credentialLabel,
                identifier: VaultSemanticIds.settingsChangePasscode,
                onPressed: active
                    ? () => unawaited(
                        _apply(
                          (presentation) => controller.changeVaultCredential(
                            resultPresentation: presentation,
                          ),
                        ),
                      )
                    : null,
              ),
            ],
          ),
          const SizedBox(height: 26),
          if (settings != null && _current) ...[
            _UnlockInputOptions(
              controller: controller,
              initialPassword: settings.usesPassword,
              active: active,
            ),
            const SizedBox(height: 26),
          ],
          _Section(
            label: 'Extra security',
            children: [
              switch (readState) {
                _UnlockSettingsReadState.loading => _Row(
                  icon: VaultIcons.shield,
                  title: 'Biometrics',
                  value: ShellCopy.loading,
                  identifier: VaultSemanticIds.settingsBiometrics,
                  chevron: false,
                ),
                _UnlockSettingsReadState.failed => _Row(
                  icon: VaultIcons.shield,
                  title: 'Biometrics',
                  value: ShellCopy.couldnTLoadTapToRetry,
                  identifier: VaultSemanticIds.settingsBiometrics,
                  onPressed: controller.canManageWalletSecurity
                      ? () => unawaited(_refresh())
                      : null,
                ),
                _UnlockSettingsReadState.available => _BoolRow(
                  icon: VaultIcons.shield,
                  title: settings!.biometricName,
                  detail: settings.biometricAvailable == false
                      ? ShellCopy.biometricUnavailable(
                          settings.biometricName,
                          android:
                              Theme.of(context).platform ==
                              TargetPlatform.android,
                        )
                      : 'An extra check after your PIN or password.',
                  identifier: VaultSemanticIds.settingsBiometrics,
                  value: settings.biometricEnabled,
                  available:
                      settings.biometricAvailable || settings.biometricEnabled,
                  changing: _applying,
                  onChanged:
                      active &&
                          (settings.biometricAvailable ||
                              settings.biometricEnabled)
                      ? (_) => unawaited(
                          _apply(
                            (presentation) =>
                                controller.configureVaultBiometrics(
                                  biometricName: settings.biometricName,
                                  resultPresentation: presentation,
                                ),
                          ),
                        )
                      : null,
                ),
              },
              if (controller.walletSecurityMessage case final message?
                  when !isVaultToastCode(message))
                _PreferenceNotice(text: AppCopy.message(message)),
            ],
          ),
        ],
      );
      return VaultTaskFrame(
        backgroundColor: context.colors.canvas,
        // Keep the title bar and one scrollable settings row in a clear pane.
        minimum: VaultTaskMinimum.withoutDock(context, 60),
        child: page,
      );
    },
  );
}
