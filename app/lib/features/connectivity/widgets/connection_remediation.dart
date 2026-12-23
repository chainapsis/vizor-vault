part of 'home_connection_warning.dart';

class _ConnectionRemediation extends StatefulWidget {
  const _ConnectionRemediation({
    required this.connections,
    required this.onIgnore,
    required this.presentation,
  });

  final ConnectionStateController connections;
  final bool Function() onIgnore;
  final HomeConnectionWarningPresentation presentation;

  @override
  State<_ConnectionRemediation> createState() => _ConnectionRemediationState();
}

class _ConnectionRemediationState extends State<_ConnectionRemediation> {
  bool _checking = false;
  int _checks = 0;

  bool get _manualPath =>
      widget.connections.observation.support == ConnectionSupport.iosPath &&
      widget.connections.observation.networkStatus ==
          NetworkConnectionStatus.unknown;

  String get _heading {
    final observation = widget.connections.observation;
    if (observation.support == ConnectionSupport.iosPath) {
      return switch (observation.networkStatus) {
        NetworkConnectionStatus.detected =>
          _checks > 0
              ? 'Network still detected.'
              : 'This phone is connected to a network',
        NetworkConnectionStatus.notDetected => 'No network detected.',
        NetworkConnectionStatus.unknown => 'Check settings manually',
      };
    }
    final noNetworkIndication =
        observation.networkStatus != NetworkConnectionStatus.detected &&
        observation.wifi != ConnectionSetting.on &&
        (observation.airplaneMode == ConnectionSetting.on ||
            observation.wifi == ConnectionSetting.off ||
            observation.networkStatus == NetworkConnectionStatus.notDetected);
    return noNetworkIndication
        ? "This phone isn't fully offline"
        : "This phone is connected to a network";
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.connections,
    builder: (context, _) {
      final observation = widget.connections.observation;
      final useCurrent =
          _checking ||
          widget.connections.settingsFailure != null ||
          homeConnectionWarningNeedsCurrentUi(observation);
      widget.presentation.showCurrentUi(useCurrent);
      if (_confirmedClear(widget.connections) &&
          ModalRoute.isCurrentOf(context) == true) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              widget.presentation.isCurrent &&
              _confirmedClear(widget.connections)) {
            Navigator.of(context).pop(true);
          }
        });
      }
      final online = observation.homeBlockingCauses.isNotEmpty;
      final c = context.colors;
      final notice =
          (widget.connections.settingsFailure != null ||
              homeConnectionWarningNeedsCurrentUi(observation))
          ? const SizedBox(width: double.infinity)
          : Swap(
              child: _checks == 0 || !online
                  ? const SizedBox(
                      key: ValueKey('none'),
                      width: double.infinity,
                    )
                  : Padding(
                      key: ValueKey(_checks),
                      padding: const EdgeInsets.only(top: VaultSpace.sm),
                      child: Semantics(
                        liveRegion: true,
                        child: BalancedText(
                          'This phone is still not offline.',
                          textAlign: TextAlign.center,
                          style: context.type.callout.copyWith(
                            color: c.warnInk,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
            );
      return _frame(context, online: online, notice: notice);
    },
  );

  // iOS shows the interface only through the decorative panel; expose the
  // existing path text to assistive technology without visible change.
  Widget _labelSignal({required Widget child}) {
    final observation = widget.connections.observation;
    final path = observation.support == ConnectionSupport.observed
        ? null
        : ModelCopy.connectionPath(observation);
    if (path == null) return child;
    return Semantics(
      container: true,
      liveRegion: true,
      label: path,
      child: child,
    );
  }

  Widget _frame(
    BuildContext context, {
    required bool online,
    required Widget notice,
  }) => VaultSheetContents(
    title: _heading,
    showTitle: false,
    onClose: _close,
    constrainBody: true,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_manualPath)
          Padding(
            padding: const EdgeInsets.only(top: 32),
            child: ExcludeSemantics(
              child: CircleAvatar(
                radius: 28,
                backgroundColor: context.colors.surfaceSunken,
                child: Icon(
                  VaultIcons.info,
                  size: 28,
                  color: context.colors.inkSecondary,
                ),
              ),
            ),
          )
        else
          _labelSignal(
            child: LayoutBuilder(
              builder: (context, bounds) {
                final panel = ConnectionSignalPanel(
                  signal: ConnectionSignal.active,
                  height: 144,
                  surface: context.colors.canvas,
                );
                if (widget.connections.observation.support !=
                        ConnectionSupport.observed ||
                    MediaQuery.textScalerOf(context).scale(16) <= 24) {
                  return panel;
                }
                return SizedBox(
                  height: 64,
                  child: FittedBox(
                    fit: BoxFit.contain,
                    child: SizedBox(
                      width: bounds.maxWidth,
                      height: 144,
                      child: panel,
                    ),
                  ),
                );
              },
            ),
          ),
        Flexible(
          key: const ValueKey('connection-remediation-body'),
          child: EdgeFade.whenScrollable(
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(
                top: EdgeFade.topHeight,
                bottom: VaultSpace.sm,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: _manualPath
                        ? _manualInstructions(context)
                        : _currentContents(context),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: VaultMotion.reduced(context)
                        ? notice
                        : AnimatedSize(
                            duration: VaultMotion.base,
                            curve: VaultMotion.easeOut,
                            alignment: Alignment.topCenter,
                            child: notice,
                          ),
                  ),
                ],
              ),
            ),
          ),
        ),
        Dock(
          children: [
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                foundation.VaultButton(
                  key: ValueKey(_checking),
                  label: _checking
                      ? ScreenCopy.homeCheckingConnection
                      : ScreenCopy.checkAgain,
                  onPressed: _checking ? null : _check,
                ),
                if (online) ...[
                  const SizedBox(height: Dock.gap),
                  VaultTextAction(
                    identifier: VaultSemanticIds.homeIgnoreConnectionWarning,
                    label: ScreenCopy.ignoreAndProceed,
                    onPressed: () {
                      Haptics.warning();
                      if (widget.onIgnore() &&
                          ModalRoute.of(context)?.isCurrent == true) {
                        Navigator.of(context).pop();
                      }
                    },
                  ),
                ],
              ],
            ),
          ],
        ),
      ],
    ),
  );

  Widget _manualInstructions(BuildContext context) {
    final colors = context.colors;
    final type = context.type;
    final secondary = type.callout.copyWith(color: colors.inkSecondary);
    Widget step(IconData icon, String title, String instruction) =>
        MergeSemantics(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, size: 22, color: colors.ink),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 4,
                    children: [
                      Text(
                        title,
                        style: type.headline.copyWith(color: colors.ink),
                      ),
                      Text(instruction, style: secondary),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );

    final location = widget.connections.observation.locationServices;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          key: ValueKey(_checks),
          container: true,
          liveRegion: true,
          child: Column(
            spacing: 6,
            children: [
              BalancedText(
                _heading,
                textAlign: TextAlign.center,
                style: type.title2.copyWith(color: colors.ink),
              ),
              BalancedText(
                "Vault couldn’t verify this phone’s network connection.",
                textAlign: TextAlign.center,
                style: secondary,
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        GroupCard(
          dividerIndent: 50,
          children: [
            step(
              VaultIcons.airplane,
              'Control Center',
              'Turn on Airplane Mode.',
            ),
            step(
              VaultIcons.settings,
              'Settings',
              'Turn off Wi-Fi and Bluetooth.',
            ),
          ],
        ),
        const SizedBox(height: 12),
        BalancedText(
          switch (location) {
            ConnectionSetting.off => 'Location Services is off.',
            ConnectionSetting.on => 'Location Services is on. For extra privacy, turn it off in Settings › Privacy & Security.',
            ConnectionSetting.unknown => 'For extra privacy, turn off Location Services in Settings › Privacy & Security.',
          },
          style: secondary,
          textAlign: TextAlign.center,
        ),
        if (widget.connections.settingsFailure case final failure?) ...[
          const SizedBox(height: 12),
          Note(controllerMessageText(failure), tone: NoteTone.danger),
        ],
      ],
    );
  }

  Widget _currentContents(BuildContext context) {
    final observation = widget.connections.observation;
    final android = observation.support == ConnectionSupport.observed;
    final active = observation.homeBlockingCauses;
    final incomplete = active.isEmpty ? observation.warning : null;
    String setting(ConnectionSetting value) => switch (value) {
      ConnectionSetting.on => ShellCopy.on,
      ConnectionSetting.off => ShellCopy.off,
      ConnectionSetting.unknown => ShellCopy.checkManually,
    };
    Widget fact(
      String label,
      ConnectionSetting state, {
      bool safeWhenOn = false,
    }) {
      final unknown = state == ConnectionSetting.unknown;
      final ok =
          state == (safeWhenOn ? ConnectionSetting.on : ConnectionSetting.off);
      final ink = unknown
          ? context.colors.inkSecondary
          : ok
          ? context.colors.ok
          : context.colors.warnInk;
      return MergeSemantics(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              ExcludeSemantics(
                child: SizedBox.square(
                  dimension: 18,
                  child: unknown
                      ? Center(
                          child: Text(
                            '—',
                            style: context.type.callout.copyWith(color: ink),
                          ),
                        )
                      : VaultIcon(
                          ok ? VaultGlyph.check : VaultGlyph.warning,
                          size: 18,
                          color: ink,
                        ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  style: context.type.callout.copyWith(
                    color: context.colors.ink,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 140),
                child: Text(
                  setting(state),
                  textAlign: TextAlign.end,
                  style: context.type.callout.copyWith(
                    color: ink,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    // Design app help text: callout, secondary ink, 4-point side inset
    // (network_gate.dart:113-114, 247).
    Widget help(String text) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: BalancedText(
        text,
        textAlign: TextAlign.center,
        style: context.type.callout.copyWith(
          color: context.colors.inkSecondary,
        ),
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        // Bottom 10 plus the column's 12 gives the design app's 22-point gap
        // between the heading group and the first fact
        // (network_gate.dart:165).
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Column(
            children: [
              LayoutBuilder(
                builder: (context, bounds) {
                  final style = context.type.title2.copyWith(
                    color: context.colors.ink,
                  );
                  final painter = TextPainter(
                    text: TextSpan(
                      text: 'This phone is connected to a network',
                      style: DefaultTextStyle.of(context).style.merge(style),
                    ),
                    textDirection: Directionality.of(context),
                    textScaler: MediaQuery.textScalerOf(context),
                  )..layout(maxWidth: bounds.maxWidth);
                  final height = painter.height;
                  painter.dispose();
                  return ConstrainedBox(
                    constraints: BoxConstraints(minHeight: height),
                    child: Center(
                      child: Semantics(
                        key: ValueKey(_checks),
                        container: true,
                        liveRegion:
                            observation.support == ConnectionSupport.iosPath,
                        child: BalancedText(
                          _heading,
                          textAlign: TextAlign.center,
                          style: style,
                        ),
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(height: 6),
              BalancedText(
                ShellCopy.turnOnAirplaneModeBeforeSigning,
                textAlign: TextAlign.center,
                style: context.type.callout.copyWith(
                  color: context.colors.inkSecondary,
                ),
              ),
            ],
          ),
        ),
        if (incomplete != null) Note(incomplete),
        if (android)
          AndroidConnectionFacts(
            observation: observation,
            onOpenSettings: (target) =>
                widget.connections.openSettings(target: target),
            checking: _checking,
          )
        else
          GroupCard(
            dividerIndent: 16,
            children: [
              if (!android &&
                  observation.networkStatus == NetworkConnectionStatus.unknown)
                fact(ScreenCopy.networkConnection, ConnectionSetting.unknown),
              fact(
                ScreenCopy.homeTurnOnAirplaneMode,
                observation.airplaneMode,
                safeWhenOn: true,
              ),
              fact(ScreenCopy.turnOffWifi, observation.wifi),
              fact(ScreenCopy.turnOffBluetooth, observation.bluetooth),
              fact(
                ScreenCopy.homeTurnOffLocationServices,
                observation.locationServices,
              ),
            ],
          ),
        if (!android) ...[
          help(ScreenCopy.openControlCenterAdvice),
          if (observation.locationServices == ConnectionSetting.on ||
              observation.locationServices == ConnectionSetting.unknown)
            help(ScreenCopy.locationSettingsAdvice),
        ],
        if (widget.connections.settingsFailure case final failure?)
          Note(controllerMessageText(failure), tone: NoteTone.danger),
      ],
    );
  }

  void _close() {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    Navigator.of(context).pop();
  }

  Future<void> _check() async {
    setState(() => _checking = true);
    await widget.connections.refresh();
    if (!mounted) return;
    final observation = widget.connections.observation;
    final report =
        widget.presentation.isCurrent &&
        widget.connections.hasObservation &&
        widget.connections.settingsFailure == null &&
        (observation.support == ConnectionSupport.iosPath ||
            !homeConnectionWarningNeedsCurrentUi(observation));
    setState(() {
      _checking = false;
      if (report) _checks++;
    });
    if (report && observation.homeBlockingCauses.isNotEmpty) {
      Haptics.warning();
    }
  }
}
