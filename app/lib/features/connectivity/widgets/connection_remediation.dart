part of 'home_connection_warning.dart';

// Both cards align their dividers and guide tips with the row labels.
const _connectionLabelInset =
    16.0 + StatusRow.compactIconSize + StatusRow.compactIconGap;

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
        _signal(context),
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
                    padding: EdgeInsets.symmetric(
                      horizontal:
                          MediaQuery.textScalerOf(context).scale(16) > 24
                          ? 8
                          : 16,
                    ),
                    child: _contents(context),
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

  Widget _signal(BuildContext context) {
    final observation = widget.connections.observation;
    if (observation.support == ConnectionSupport.iosPath &&
        observation.networkStatus != NetworkConnectionStatus.detected) {
      return Padding(
        padding: const EdgeInsets.only(top: 26),
        child: ExcludeSemantics(
          child: CircleAvatar(
            radius: 28,
            backgroundColor: context.colors.surfaceSunken,
            child: Icon(
              _manualPath ? VaultIcons.info : VaultIcons.wifiOff,
              size: 28,
              color: context.colors.inkSecondary,
            ),
          ),
        ),
      );
    }
    return SizedBox(
      height: MediaQuery.textScalerOf(context).scale(16) > 24 ? 64 : 100,
      child: LayoutBuilder(
        builder: (context, bounds) => FittedBox(
          fit: BoxFit.contain,
          child: SizedBox(
            width: bounds.maxWidth,
            child: ConnectionSignalPanel(
              signal: ConnectionSignal.active,
              height: 124,
              surface: context.colors.canvas,
            ),
          ),
        ),
      ),
    );
  }

  Widget _contents(BuildContext context) {
    final observation = widget.connections.observation;
    final android = observation.support == ConnectionSupport.observed;
    final path = ModelCopy.connectionPathValue(observation);
    final location = observation.locationServices;
    final incomplete = android && observation.homeBlockingCauses.isEmpty
        ? observation.warning
        : null;
    final subtitle = android
        ? ShellCopy.turnOnAirplaneModeBeforeSigning
        : switch (observation.networkStatus) {
            NetworkConnectionStatus.unknown =>
              'Vault couldn’t verify this phone’s network connection.',
            NetworkConnectionStatus.notDetected =>
              'Wi-Fi and Bluetooth can still be on.',
            NetworkConnectionStatus.detected => null,
          };
    final style = context.type.title2.copyWith(color: context.colors.ink);
    Widget title = BalancedText(
      _heading,
      textAlign: TextAlign.center,
      style: style,
    );
    // Keep the signal and sheet still when a recheck shortens the heading.
    if (android ||
        observation.networkStatus == NetworkConnectionStatus.detected) {
      final text = title;
      title = LayoutBuilder(
        builder: (context, bounds) {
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
            child: Center(child: text),
          );
        },
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          key: ValueKey(_checks),
          container: true,
          liveRegion: !android,
          child: Column(
            spacing: 6,
            children: [
              title,
              if (subtitle != null)
                BalancedText(
                  subtitle,
                  textAlign: TextAlign.center,
                  style: context.type.callout.copyWith(
                    color: context.colors.inkSecondary,
                  ),
                ),
            ],
          ),
        ),
        if (incomplete != null) ...[
          const SizedBox(height: 12),
          Note(incomplete),
        ],
        if (android ||
            path != null ||
            location != ConnectionSetting.unknown) ...[
          const SizedBox(height: 14),
          Semantics(
            header: true,
            child: const SectionLabel('Vizor Vault checks'),
          ),
          if (android)
            AndroidConnectionFacts(
              observation: observation,
              onOpenSettings: (target) =>
                  widget.connections.openSettings(target: target),
              checking: _checking,
            )
          else
            GroupCard(
              dividerIndent: _connectionLabelInset,
              children: [
                if (path != null)
                  Semantics(
                    container: true,
                    liveRegion: true,
                    excludeSemantics: true,
                    label: ModelCopy.connectionPath(observation),
                    child: StatusRow(
                      compactIcon: true,
                      label: ScreenCopy.network,
                      state:
                          observation.networkStatus ==
                              NetworkConnectionStatus.detected
                          ? CheckState.warn
                          : CheckState.ok,
                      value: path,
                    ),
                  ),
                if (location != ConnectionSetting.unknown)
                  MergeSemantics(
                    child: StatusRow(
                      compactIcon: true,
                      label: ScreenCopy.locationServices,
                      state: location == ConnectionSetting.on
                          ? CheckState.warn
                          : CheckState.ok,
                      value: location == ConnectionSetting.on
                          ? ShellCopy.on
                          : ShellCopy.off,
                    ),
                  ),
              ],
            ),
        ],
        if (!android) ...[
          const SizedBox(height: 14),
          Semantics(header: true, child: const SectionLabel('You confirm')),
          _ConnectionGuides(
            includeLocation: location == ConnectionSetting.unknown,
          ),
        ],
        if (widget.connections.settingsFailure case final failure?) ...[
          const SizedBox(height: 12),
          Note(controllerMessageText(failure), tone: NoteTone.danger),
        ],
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
