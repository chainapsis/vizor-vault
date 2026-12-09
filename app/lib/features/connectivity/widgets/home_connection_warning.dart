import 'package:material_ui/material_ui.dart';

import 'dart:math' as math;

import '../../../core/design/haptics.dart';
import '../../../core/design/theme/design_tokens.dart'
    show VaultMotion, VaultSizing, VaultSheetTokens;
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/pressable.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/widgets/edge_fade.dart';
import '../../../core/design/theme/tokens.dart' show VaultSpace;
import '../../../core/design/widgets/step_scaffold.dart' show Dock;
import '../../../core/design/widgets/vault_button.dart' as foundation;
import '../../../core/design/motion/swap.dart';

import '../native/connection_state_client.dart';
import '../../../app/app_controller.dart';
import 'connection_path_notice.dart';
import 'connection_signal_panel.dart';
import '../state/connection_state_controller.dart';
import '../../../core/copy/controller_copy.dart';
import '../../../core/copy/model_copy.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/copy/shell_copy.dart';
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';

import '../../../core/design/widgets/vault_sheet.dart';
import '../../../core/design/widgets/note.dart';
import '../../../core/design/motion/vault_motion.dart' show VaultIosEdgeBack;

class _AndroidConnectionFacts extends StatelessWidget {
  const _AndroidConnectionFacts({
    required this.connections,
    required this.checking,
  });
  final ConnectionStateController connections;
  final bool checking;

  @override
  Widget build(BuildContext context) {
    final observation = connections.observation;
    final facts = [
      (
        ScreenCopy.homeTurnOnAirplaneMode,
        observation.airplaneMode,
        true,
        ConnectionSettingsTarget.airplane,
      ),
      (
        ScreenCopy.turnOffWifi,
        observation.wifi,
        false,
        ConnectionSettingsTarget.wifi,
      ),
      (
        ScreenCopy.turnOffBluetooth,
        observation.bluetooth,
        false,
        ConnectionSettingsTarget.bluetooth,
      ),
      (
        ScreenCopy.homeTurnOffLocationServices,
        observation.locationServices,
        false,
        ConnectionSettingsTarget.location,
      ),
    ];
    String value(ConnectionSetting state) => switch (state) {
      ConnectionSetting.on => ShellCopy.on,
      ConnectionSetting.off => ShellCopy.off,
      ConnectionSetting.unknown => ShellCopy.checkManually,
    };
    final style = context.type.callout;
    final valueStyle = style.copyWith(fontWeight: FontWeight.w500);
    Size textSize(
      String text,
      TextStyle style, [
      double width = double.infinity,
    ]) {
      final painter = TextPainter(
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        text: TextSpan(text: text, style: style),
      )..layout(maxWidth: math.max(1, width));
      final size = painter.size;
      painter.dispose();
      return size;
    }

    return LayoutBuilder(
      builder: (context, bounds) {
        // Reserve the chevron column for every row, including observed-safe facts.
        final available = math.max(1.0, bounds.maxWidth - 24 - 26 - 8 - 20);
        var naturalValue = 0.0, longestValue = 0.0, longestLabel = 0.0;
        for (final fact in facts) {
          naturalValue = math.max(
            naturalValue,
            textSize(value(fact.$2), valueStyle).width,
          );
          for (final word in value(fact.$2).split(' ')) {
            longestValue = math.max(
              longestValue,
              textSize(word, valueStyle).width,
            );
          }
          for (final word in fact.$1.split(' ')) {
            longestLabel = math.max(longestLabel, textSize(word, style).width);
          }
        }
        final stacked = longestLabel + longestValue + 8 > available;
        final valueWidth = math.min(
          140.0,
          math.max(longestValue, math.min(naturalValue, available * .4)),
        );
        final labelWidth = stacked
            ? available
            : math.max(1.0, available - valueWidth);
        var labelHeight = 0.0, valueHeight = 0.0;
        for (final fact in facts) {
          labelHeight = math.max(
            labelHeight,
            textSize(fact.$1, style, labelWidth).height,
          );
          valueHeight = math.max(
            valueHeight,
            textSize(
              value(fact.$2),
              valueStyle,
              stacked ? available : valueWidth,
            ).height,
          );
        }
        final height = math.max(
          44.0,
          16.0 +
              (stacked
                  ? labelHeight + 6 + valueHeight
                  : math.max(labelHeight, valueHeight)),
        );
        return GroupCard(
          dividerIndent: 16,
          children: [
            for (final fact in facts)
              Builder(
                builder: (context) {
                  final unknown = fact.$2 == ConnectionSetting.unknown;
                  final ok =
                      fact.$2 ==
                      (fact.$3 ? ConnectionSetting.on : ConnectionSetting.off);
                  final actionable = !ok;
                  final ink = unknown
                      ? context.colors.inkSecondary
                      : ok
                      ? context.colors.ok
                      : context.colors.warnInk;
                  final id = 'vault.connection.setting.${fact.$4.name}';
                  Widget content() => SizedBox(
                    height: height,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      child: Row(
                        children: [
                          SizedBox.square(
                            dimension: 18,
                            child: unknown
                                ? Center(
                                    child: Text(
                                      '—',
                                      style: style.copyWith(color: ink),
                                    ),
                                  )
                                : VaultIcon(
                                    ok ? VaultGlyph.check : VaultGlyph.warning,
                                    size: 18,
                                    color: ink,
                                  ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: stacked
                                ? Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Text(
                                        fact.$1,
                                        style: style.copyWith(
                                          color: context.colors.ink,
                                        ),
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        value(fact.$2),
                                        textAlign: TextAlign.end,
                                        style: valueStyle.copyWith(color: ink),
                                      ),
                                    ],
                                  )
                                : Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          fact.$1,
                                          style: style.copyWith(
                                            color: context.colors.ink,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      SizedBox(
                                        width: valueWidth,
                                        child: Text(
                                          value(fact.$2),
                                          textAlign: TextAlign.end,
                                          style: valueStyle.copyWith(
                                            color: ink,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                          ),
                          const SizedBox(width: 4),
                          SizedBox(
                            width: 16,
                            child: actionable
                                ? Icon(
                                    VaultIcons.chevronRight,
                                    size: 16,
                                    color: ink,
                                  )
                                : null,
                          ),
                        ],
                      ),
                    ),
                  );
                  if (!actionable) {
                    return Semantics(
                      key: ValueKey(id),
                      identifier: id,
                      label: '${fact.$1}, ${value(fact.$2)}',
                      excludeSemantics: true,
                      child: content(),
                    );
                  }
                  return Pressable(
                    identifier: id,
                    semanticLabel:
                        '${fact.$1}, ${value(fact.$2)}, opens settings',
                    scale: 1,
                    onPressed: checking
                        ? null
                        : () => connections.openSettings(target: fact.$4),
                    builder: (context, pressed) => ColoredBox(
                      color: pressed
                          ? context.colors.surfaceSunken
                          : Colors.transparent,
                      child: content(),
                    ),
                  );
                },
              ),
          ],
        );
      },
    );
  }
}

bool homeConnectionWarningNeedsCurrentUi(ConnectionObservation observation) =>
    [
      observation.airplaneMode,
      observation.wifi,
      observation.bluetooth,
      observation.locationServices,
    ].contains(ConnectionSetting.unknown) ||
    (observation.support != ConnectionSupport.observed &&
        observation.networkStatus == NetworkConnectionStatus.unknown);

/// Owns only this informational sheet, so a private-state notice can replace it.
class HomeConnectionWarningPresentation {
  HomeConnectionWarningPresentation({this.onCurrentUiChanged});

  final ValueChanged<bool>? onCurrentUiChanged;
  ModalRoute<dynamic>? _route;
  bool _retired = false;
  bool _usesCurrentUi = false;

  bool get isCurrent => !_retired && _route?.isCurrent == true;
  bool get usesCurrentUi => _usesCurrentUi;

  void showCurrentUi(bool value) {
    if (_retired || value == _usesCurrentUi) return;
    _usesCurrentUi = value;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (isCurrent && _usesCurrentUi == value) {
        onCurrentUiChanged?.call(value);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void attach(ModalRoute<dynamic> route) {
    _route = route;
    if (_retired) _remove(route);
  }

  void retire() {
    _retired = true;
    if (_route case final route?) _remove(route);
  }

  void _remove(ModalRoute<dynamic> route) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final navigator = route.navigator;
      if (route.isActive && navigator?.mounted == true) {
        navigator!.removeRoute(route);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }
}

Future<void> showHomeConnectionWarning(
  BuildContext context,
  AppController controller, {
  required HomeConnectionWarningPresentation presentation,
}) async {
  final connections = controller.connections;
  if (connections == null ||
      connections.observation.homeBlockingCauses.isEmpty) {
    return;
  }
  final walletEpoch = controller.walletPresentationEpoch;
  final maxHeight = VaultFloatingSheet.maxHeightFor(context);
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    clipBehavior: Clip.none,
    showDragHandle: false,
    elevation: 0,
    barrierColor: VaultSheetTokens.scrim,
    constraints: const BoxConstraints(maxWidth: VaultSizing.contentWidth),
    backgroundColor: Colors.transparent,
    sheetAnimationStyle: VaultMotion.reduced(context)
        ? AnimationStyle.noAnimation
        : const AnimationStyle(
            duration: VaultSheetTokens.enter,
            reverseDuration: VaultSheetTokens.exit,
          ),
    builder: (context) {
      presentation.attach(ModalRoute.of(context)!);
      return _ConnectionRemediation(
        connections: connections,
        maxHeight: maxHeight,
        onCurrentUiChanged: presentation.showCurrentUi,
        onIgnore: () {
          if (!presentation.isCurrent) return false;
          controller.ignoreHomeConnectionWarning(walletEpoch: walletEpoch);
          return true;
        },
      );
    },
  );
}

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
              LayoutBuilder(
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
                        foundation.VaultButton.plain(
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

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        Column(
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
        if (incomplete != null) Note(incomplete),
        if (!android && ModelCopy.connectionPath(observation) != null)
          ConnectionPathNotice(observation),
        if (android)
          _AndroidConnectionFacts(
            connections: widget.connections,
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
        if (android) ...[
          if (!active.contains(ConnectionWarningCause.wifiOn) &&
              !active.contains(ConnectionWarningCause.bluetoothOn) &&
              [
                observation.airplaneMode,
                observation.wifi,
                observation.bluetooth,
              ].contains(ConnectionSetting.unknown))
            Text(
              ScreenCopy.homeConnectionSettingsAdvice,
              style: context.type.footnote.copyWith(
                color: context.colors.inkSecondary,
              ),
            ),
          if (observation.locationServices == ConnectionSetting.unknown)
            Text(
              ScreenCopy.homeLocationSettingsAdvice,
              style: context.type.footnote.copyWith(
                color: context.colors.inkSecondary,
              ),
            ),
        ] else ...[
          const Text(ScreenCopy.openControlCenterAdvice),
          if (active.contains(ConnectionWarningCause.locationServicesOn) ||
              observation.locationServices == ConnectionSetting.unknown)
            const Text(ScreenCopy.locationSettingsAdvice),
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

/// A display-only warning for an admitted scan or frozen review.
class HomeConnectionWarningStrip extends StatelessWidget {
  const HomeConnectionWarningStrip({super.key, required this.connections});

  final ConnectionStateController connections;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: connections,
    builder: (context, _) {
      final observation = connections.observation;
      if (observation.homeBlockingCauses.isEmpty) {
        return const SizedBox.shrink();
      }
      return Semantics(
        liveRegion: true,
        child: Padding(
          padding: const EdgeInsets.only(top: 24, bottom: 16),
          child: const Note(ScreenCopy.connectedToNetwork, tone: NoteTone.warn),
        ),
      );
    },
  );
}
