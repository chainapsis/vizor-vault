import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/pressable.dart';
import '../../connectivity/native/connection_state_client.dart';
import '../../connectivity/presentation/device_check_projection.dart';
import '../../connectivity/widgets/device_check_groups.dart';
import '../../../core/l10n/vault_l10n.dart';

/// The design's three presentation categories, containing observed facts only.
/// Classification, confirmation identity and admission remain with their owners.
class SetupDeviceCheckGroups {
  const SetupDeviceCheckGroups({
    required this.checks,
    required this.confirmed,
    required this.onToggle,
    required this.preparing,
    this.pending = false,
    this.resolved = 3,
    this.onOpenSettings,
  });

  final DeviceCheckProjection checks;
  final bool Function(DeviceCheckId) confirmed;
  final ValueChanged<DeviceCheckId>? onToggle;
  final bool preparing, pending;
  final int resolved;
  final ValueChanged<ConnectionSettingsTarget>? onOpenSettings;

  List<Widget> get sections {
    final rows = <Widget>[];
    void category(List<DeviceCheckId> ids, String label, int stage) {
      final facts = [
        for (final id in ids) ...checks.observed.where((fact) => fact.id == id),
      ];
      if (facts.isEmpty) return;
      // A partially observable category must name only its observed members.
      final complete = facts.length == ids.length;
      final actualLabel = complete
          ? label
          : facts
                .map(
                  (fact) => switch (fact.id) {
                    DeviceCheckId.airplaneMode => l10n.airplaneModeFact(l10nOs),
                    DeviceCheckId.wifi => l10n.wifi,
                    DeviceCheckId.bluetooth => l10n.bluetooth,
                    DeviceCheckId.locationServices =>
                      preparing
                          ? l10n.homeTurnOffLocationServices
                          : l10n.locationServices,
                    _ => deviceCheckLabel(fact.id),
                  },
                )
                .join(' & ');
      final reading =
          pending ||
          resolved < stage ||
          facts.any((fact) => fact.value == DeviceCheckValue.pending);
      final unsafe = facts.where((fact) => !deviceCheckIsSafe(fact)).toList();
      String value() {
        if (facts.length == 1) {
          return switch (facts.single.value) {
            DeviceCheckValue.on => l10n.onState,
            DeviceCheckValue.off => l10n.settingOff,
            DeviceCheckValue.detected => l10n.detected,
            DeviceCheckValue.notDetected => l10n.notDetected,
            DeviceCheckValue.pending => l10n.homeCheckingConnection,
          };
        }
        if (unsafe.any((fact) => fact.id == DeviceCheckId.wifi)) {
          return preparing ? l10n.wifi : l10n.active;
        }
        if (unsafe.any((fact) => fact.id == DeviceCheckId.airplaneMode)) {
          return l10n.airplaneOff(l10nOs);
        }
        return unsafe.isEmpty
            ? l10n.settingOff
            : preparing
            ? l10n.onState
            : l10n.active;
      }

      final target = reading || unsafe.isEmpty
          ? null
          : switch (unsafe.first.id) {
              DeviceCheckId.airplaneMode => ConnectionSettingsTarget.airplane,
              DeviceCheckId.wifi => ConnectionSettingsTarget.wifi,
              DeviceCheckId.bluetooth => ConnectionSettingsTarget.bluetooth,
              DeviceCheckId.locationServices =>
                ConnectionSettingsTarget.location,
              _ => null,
            };
      final status = reading
          ? CheckState.pending
          : unsafe.isEmpty
          ? CheckState.ok
          : CheckState.warn;
      final row = StatusRow(
        label: actualLabel,
        state: status,
        value: reading ? null : value(),
        reservePendingValue: true,
      );
      if (target == null || onOpenSettings == null) {
        rows.add(row);
      } else {
        rows.add(
          Pressable(
            identifier: 'vault.connection.setting.${target.name}',
            semanticLabel: l10n.opensSettings(actualLabel, value()),
            scale: 1,
            onPressed: () => onOpenSettings!(target),
            builder: (context, pressed) => ColoredBox(
              color: pressed
                  ? context.colors.surfaceSunken
                  : Colors.transparent,
              child: Stack(
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: row,
                  ),
                  Positioned(
                    right: 8,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: Icon(
                        VaultIcons.chevronRight,
                        size: 12,
                        color: context.colors.inkTertiary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      }
    }

    category(
      [DeviceCheckId.phonePasscode],
      preparing ? l10n.setAPhonePasscode(l10nOs) : l10n.phonePasscode(l10nOs),
      1,
    );
    if (checks.observed.any((fact) => fact.id == DeviceCheckId.networkPath)) {
      category([DeviceCheckId.networkPath], l10n.networkConnection, 2);
    } else {
      category(
        [
          DeviceCheckId.airplaneMode,
          DeviceCheckId.wifi,
          if (!preparing) DeviceCheckId.bluetooth,
        ],
        preparing ? l10n.disconnectFromAllNetworks : l10n.networkAndBluetooth,
        2,
      );
    }
    category(
      [DeviceCheckId.locationServices, if (preparing) DeviceCheckId.bluetooth],
      preparing
          ? l10n.turnOffLocationServicesAndBluetooth
          : l10n.locationServices,
      3,
    );

    final completed = !preparing && checks.manual.every(confirmed);
    return [
      if (rows.isNotEmpty) ...[
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: SectionLabel(l10n.vizorVaultChecks),
        ),
        GroupCard(children: rows),
      ],
      if (checks.manual.isNotEmpty) ...[
        if (rows.isNotEmpty) const SizedBox(height: 24),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: SectionLabel(completed ? l10n.youConfirmed : l10n.youConfirm),
        ),
        GroupCard(
          children: [
            for (final id in checks.manual)
              if (!completed)
                ConfirmRow(
                  key: ValueKey(id),
                  identifier: deviceCheckIdentifier(id, setup: true),
                  label: id == DeviceCheckId.airplaneMode
                      ? l10n.turnOnAirplaneModeTask(l10nOs)
                      : deviceCheckLabel(id, preparing: true),
                  checked: confirmed(id),
                  onChanged: onToggle == null ? null : (_) => onToggle!(id),
                )
              else
                StatusRow(
                  key: ValueKey(id),
                  label: switch (id) {
                    DeviceCheckId.phonePasscode => l10n.phonePasscodeIsSet(
                      l10nOs,
                    ),
                    DeviceCheckId.networkPath => l10n.networkConnectionChecked,
                    DeviceCheckId.airplaneMode => l10n.airplaneModeIsOn(l10nOs),
                    DeviceCheckId.wifi => l10n.wiFiIsOff,
                    DeviceCheckId.bluetooth => l10n.bluetoothIsOff,
                    DeviceCheckId.locationServices =>
                      l10n.locationServicesOffFact,
                    DeviceCheckId.systemUpdate => l10n.systemIsUpToDate,
                    DeviceCheckId.paper => l10n.penAndPaperAreReady,
                  },
                  state: confirmed(id) ? CheckState.ok : CheckState.idle,
                ),
          ],
        ),
      ],
    ];
  }
}
