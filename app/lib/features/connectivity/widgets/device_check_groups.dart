import 'package:material_ui/material_ui.dart';

import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/pressable.dart';
import '../presentation/device_check_projection.dart';

String deviceCheckLabel(DeviceCheckId id, {bool preparing = false}) =>
    switch (id) {
      DeviceCheckId.phonePasscode =>
        preparing ? 'Set a phone passcode' : 'Phone passcode',
      DeviceCheckId.networkPath =>
        preparing ? 'Check network connection' : 'Network connection',
      DeviceCheckId.airplaneMode =>
        preparing ? 'Turn on Airplane Mode' : 'Airplane Mode',
      DeviceCheckId.wifi => preparing ? 'Turn off Wi-Fi' : 'Wi-Fi',
      DeviceCheckId.bluetooth => preparing ? 'Turn off Bluetooth' : 'Bluetooth',
      DeviceCheckId.locationServices =>
        preparing ? 'Turn off Location Services' : 'Location Services',
      DeviceCheckId.systemUpdate => 'Update the system',
      DeviceCheckId.paper => 'Have pen and paper',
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
    this.showPendingIndicators = true,
    this.resolved = 3,
    this.groupGap = 24,
    this.currentUi = false,
    this.onOpenConnectionSettings,
  });

  final DeviceCheckProjection checks;
  final bool Function(DeviceCheckId) confirmed;
  final ValueChanged<DeviceCheckId>? onToggle;
  final bool setup, preparing, pending;
  final bool showPendingIndicators;
  final int resolved;
  final double groupGap;
  final bool currentUi;
  final VoidCallback? onOpenConnectionSettings;

  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: sections);

  List<Widget> get sections => [
    if (checks.observed.isNotEmpty) ...[
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: const SectionLabel('Vizor Vault checks'),
      ),
      GroupCard(children: [for (final fact in checks.observed) _fact(fact)]),
    ],
    if (checks.manual.isNotEmpty) ...[
      if (checks.observed.isNotEmpty) SizedBox(height: groupGap),
      const Align(
        alignment: AlignmentDirectional.centerStart,
        child: SectionLabel('You confirm'),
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
      showPendingIndicator: showPendingIndicators,
      currentUi: currentUi,
      label: deviceCheckLabel(fact.id, preparing: preparing),
      key: ValueKey(fact.id),
      value: reading || resolved < stage
          ? null
          : switch (fact.value) {
              DeviceCheckValue.on => 'On',
              DeviceCheckValue.off => 'Off',
              DeviceCheckValue.detected => 'Detected',
              DeviceCheckValue.notDetected => 'Not detected',
              DeviceCheckValue.pending => null,
            },
      state: reading || resolved < stage
          ? CheckState.pending
          : safe
          ? CheckState.ok
          : CheckState.warn,
    );
    return fact.id == DeviceCheckId.wifi && onOpenConnectionSettings != null
        ? Pressable(
            identifier: VaultSemanticIds.actionOpenSettings,
            semanticLabel: 'Wi-Fi',
            onPressed: onOpenConnectionSettings,
            child: row,
          )
        : row;
  }
}
