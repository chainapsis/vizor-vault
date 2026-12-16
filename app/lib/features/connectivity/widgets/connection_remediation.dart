part of 'home_connection_warning.dart';

class _ConnectionRemediation extends StatefulWidget {
  const _ConnectionRemediation({
    required this.connections,
    required this.onIgnore,
    required this.maxHeight,
    required this.onCurrentUiChanged,
  });

  final ConnectionStateController connections;
  final bool Function() onIgnore;
  final double maxHeight;
  final ValueChanged<bool> onCurrentUiChanged;

  @override
  State<_ConnectionRemediation> createState() => _ConnectionRemediationState();
}

class _ConnectionRemediationState extends State<_ConnectionRemediation> {
  bool _checking = false;
  int _misses = 0;

  String get _heading {
    final observation = widget.connections.observation;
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
      widget.onCurrentUiChanged(useCurrent);
      final online = observation.homeBlockingCauses.isNotEmpty;
      final c = context.colors;
      final notice =
          (widget.connections.settingsFailure != null ||
              homeConnectionWarningNeedsCurrentUi(observation))
          ? const SizedBox(width: double.infinity)
          : Swap(
              child: _misses == 0 || !online
                  ? const SizedBox(
                      key: ValueKey('none'),
                      width: double.infinity,
                    )
                  : Padding(
                      key: ValueKey(_misses),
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
  }) => PopScope(
    child: VaultIosEdgeBack(
      enabled: true,
      onBack: _close,
      child: VaultFloatingSheet(
        maxHeight: widget.maxHeight,
        child: VaultSheetContents(
          title: _heading,
          showTitle: false,
          onClose: _close,
          constrainBody: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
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
                          child: _currentContents(context),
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
                          identifier:
                              VaultSemanticIds.homeIgnoreConnectionWarning,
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
        ),
      ),
    ),
  );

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
                      child: BalancedText(
                        _heading,
                        textAlign: TextAlign.center,
                        style: style,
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
          if (active.contains(ConnectionWarningCause.locationServicesOn) ||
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
    final offline =
        widget.connections.settingsFailure == null &&
        switch (observation.support) {
          ConnectionSupport.observed =>
            observation.airplaneMode != ConnectionSetting.off &&
                observation.wifi == ConnectionSetting.off &&
                observation.bluetooth == ConnectionSetting.off &&
                observation.locationServices == ConnectionSetting.off,
          ConnectionSupport.iosPath =>
            observation.networkStatus == NetworkConnectionStatus.notDetected &&
                observation.locationServices == ConnectionSetting.off,
          ConnectionSupport.staticOnly => false,
        };
    final currentUi =
        widget.connections.settingsFailure != null ||
        homeConnectionWarningNeedsCurrentUi(widget.connections.observation);
    setState(() {
      _checking = false;
      if (!offline && !currentUi) _misses++;
    });
    if (!currentUi) {
      if (offline) {
        Haptics.success();
      } else {
        Haptics.warning();
      }
    }
    if (offline && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop();
    }
  }
}
