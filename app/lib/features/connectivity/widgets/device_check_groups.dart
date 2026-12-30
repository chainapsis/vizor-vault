import 'package:material_ui/material_ui.dart';

import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/widgets/grouped.dart';
import '../presentation/device_check_projection.dart';
import '../../../core/l10n/vault_l10n.dart';

String deviceCheckLabel(
  DeviceCheckId id, {
  bool preparing = false,
}) => switch (id) {
  DeviceCheckId.phonePasscode =>
    preparing ? l10n.setAPhonePasscode(l10nOs) : l10n.phonePasscode(l10nOs),
  DeviceCheckId.networkPath =>
    preparing ? l10n.checkNetworkConnection : l10n.networkConnection,
  DeviceCheckId.airplaneMode =>
    preparing ? l10n.homeTurnOnAirplaneMode(l10nOs) : l10n.airplaneMode(l10nOs),
  DeviceCheckId.wifi => preparing ? l10n.turnOffWifi : l10n.wifi,
  DeviceCheckId.bluetooth => preparing ? l10n.turnOffBluetooth : l10n.bluetooth,
  DeviceCheckId.locationServices =>
    preparing ? l10n.homeTurnOffLocationServices : l10n.locationServices,
  DeviceCheckId.systemUpdate => l10n.updateTheSystem,
  DeviceCheckId.paper => l10n.havePenAndPaper,
};

String deviceCheckIdentifier(DeviceCheckId id, {required bool setup}) => setup
    ? switch (id) {
        DeviceCheckId.phonePasscode =>
          VaultSemanticIds.setupConfirmPhonePasscode,
        DeviceCheckId.networkPath => VaultSemanticIds.setupConfirmOffline,
        DeviceCheckId.airplaneMode => VaultSemanticIds.setupConfirmAirplane,
        DeviceCheckId.wifi => VaultSemanticIds.setupConfirmWifi,
        DeviceCheckId.bluetooth => VaultSemanticIds.setupConfirmBluetooth,
        DeviceCheckId.locationServices => VaultSemanticIds.setupConfirmLocation,
        DeviceCheckId.systemUpdate => VaultSemanticIds.setupConfirmUpdate,
        DeviceCheckId.paper => VaultSemanticIds.setupConfirmPaper,
      }
    : 'vault.settings.confirm_${switch (id) {
        DeviceCheckId.networkPath => 'network_path',
        DeviceCheckId.airplaneMode => 'airplane',
        DeviceCheckId.locationServices => 'location',
        _ => id.name,
      }}';

/// The two groups share classification and identity, never an admission policy.
class DeviceCheckGroups extends StatelessWidget {
  const DeviceCheckGroups({
    super.key,
    required this.checks,
    required this.confirmed,
    required this.onToggle,
    this.setup = false,
    this.preparing = false,
    this.pending = false,
    this.resolved = 3,
    this.groupGap = 24,
    this.currentUi = false,
    this.connectionFacts,
  });

  final DeviceCheckProjection checks;
  final bool Function(DeviceCheckId) confirmed;
  final ValueChanged<DeviceCheckId>? onToggle;
  final bool setup, preparing, pending;
  final int resolved;
  final double groupGap;
  final bool currentUi;
  final Widget? connectionFacts;

  bool _radio(DeviceCheckId id) => const {
    DeviceCheckId.airplaneMode,
    DeviceCheckId.wifi,
    DeviceCheckId.bluetooth,
    DeviceCheckId.locationServices,
  }.contains(id);

  List<ObservedDeviceCheck> get _observed => checks.observed
      .where((fact) => connectionFacts == null || !_radio(fact.id))
      .toList();

  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: sections);

  List<Widget> get sections => [
    if (_observed.isNotEmpty || connectionFacts != null) ...[
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: SectionLabel(l10n.vizorVaultChecks),
      ),
      if (_observed.isNotEmpty)
        GroupCard(children: [for (final fact in _observed) _fact(fact)]),
      if (connectionFacts != null) ...[
        if (_observed.isNotEmpty) const SizedBox(height: 12),
        connectionFacts!,
      ],
    ],
    if (checks.manual.isNotEmpty) ...[
      if (_observed.isNotEmpty || connectionFacts != null)
        SizedBox(height: groupGap),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: SectionLabel(l10n.youConfirm),
      ),
      GroupCard(
        children: [
          for (final id in checks.manual)
            ConfirmRow(
              key: ValueKey(id),
              identifier: deviceCheckIdentifier(id, setup: setup),
              label: deviceCheckLabel(id, preparing: true),
              checked: confirmed(id),
              onChanged: onToggle == null ? null : (_) => onToggle!(id),
            ),
        ],
      ),
    ],
  ];

  Widget _fact(ObservedDeviceCheck fact) {
    final safe = deviceCheckIsSafe(fact);
    final reading = pending || fact.value == DeviceCheckValue.pending;
    final stage = switch (fact.id) {
      DeviceCheckId.phonePasscode => 1,
      DeviceCheckId.locationServices => 3,
      _ => 2,
    };
    final row = StatusRow(
      currentUi: currentUi,
      label: deviceCheckLabel(fact.id, preparing: preparing),
      key: ValueKey(fact.id),
      value: reading || resolved < stage
          ? null
          : switch (fact.value) {
              DeviceCheckValue.on => l10n.onState,
              DeviceCheckValue.off => l10n.settingOff,
              DeviceCheckValue.detected => l10n.detected,
              DeviceCheckValue.notDetected => l10n.notDetected,
              DeviceCheckValue.pending => null,
            },
      state: reading || resolved < stage
          ? CheckState.pending
          : safe
          ? CheckState.ok
          : CheckState.warn,
    );
    return row;
  }
}
