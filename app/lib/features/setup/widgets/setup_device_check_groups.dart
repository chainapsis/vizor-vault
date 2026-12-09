import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/pressable.dart';
import '../../connectivity/native/connection_state_client.dart';
import '../../connectivity/presentation/device_check_projection.dart';
import '../../connectivity/widgets/device_check_groups.dart';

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
                    DeviceCheckId.airplaneMode => 'Airplane mode',
                    DeviceCheckId.wifi => 'Wi-Fi',
                    DeviceCheckId.bluetooth => 'Bluetooth',
                    DeviceCheckId.locationServices =>
                      preparing
                          ? 'Turn off Location Services'
                          : 'Location Services',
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
            DeviceCheckValue.on => 'On',
            DeviceCheckValue.off => 'Off',
            DeviceCheckValue.detected => 'Detected',
            DeviceCheckValue.notDetected => 'Not detected',
            DeviceCheckValue.pending => 'Checking…',
          };
        }
        if (unsafe.any((fact) => fact.id == DeviceCheckId.wifi)) {
          return preparing ? 'Wi-Fi' : 'Active';
        }
        if (unsafe.any((fact) => fact.id == DeviceCheckId.airplaneMode)) {
          return 'Airplane off';
        }
        return unsafe.isEmpty
            ? 'Off'
            : preparing
            ? 'On'
            : 'Active';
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
            semanticLabel: '$actualLabel, ${value()}, opens settings',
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
      preparing ? 'Set a phone passcode' : 'Phone passcode',
      1,
    );
    if (checks.observed.any((fact) => fact.id == DeviceCheckId.networkPath)) {
      category([DeviceCheckId.networkPath], 'Network connection', 2);
    } else {
      category(
        [
          DeviceCheckId.airplaneMode,
          DeviceCheckId.wifi,
          if (!preparing) DeviceCheckId.bluetooth,
        ],
        preparing ? 'Disconnect from all networks' : 'Network & Bluetooth',
        2,
      );
    }
    category(
      [DeviceCheckId.locationServices, if (preparing) DeviceCheckId.bluetooth],
      preparing
          ? 'Turn off Location Services & Bluetooth'
          : 'Location Services',
      3,
    );

    final completed = !preparing && checks.manual.every(confirmed);
    return [
      if (rows.isNotEmpty) ...[
        const Align(
          alignment: AlignmentDirectional.centerStart,
          child: SectionLabel('Vizor Vault checks'),
        ),
        GroupCard(children: rows),
      ],
      if (checks.manual.isNotEmpty) ...[
        if (rows.isNotEmpty) const SizedBox(height: 24),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: SectionLabel(completed ? 'You confirmed' : 'You confirm'),
        ),
        GroupCard(
          children: [
            for (final id in checks.manual)
              if (!completed)
                ConfirmRow(
                  key: ValueKey(id),
                  identifier: deviceCheckIdentifier(id, setup: true),
                  label: id == DeviceCheckId.airplaneMode
                      ? 'Turn on Airplane mode'
                      : deviceCheckLabel(id, preparing: true),
                  checked: confirmed(id),
                  onChanged: onToggle == null ? null : (_) => onToggle!(id),
                )
              else
                StatusRow(
                  key: ValueKey(id),
                  label: switch (id) {
                    DeviceCheckId.phonePasscode => 'Phone passcode is set',
                    DeviceCheckId.networkPath => 'Network connection checked',
                    DeviceCheckId.airplaneMode => 'Airplane mode is on',
                    DeviceCheckId.wifi => 'Wi-Fi is off',
                    DeviceCheckId.bluetooth => 'Bluetooth is off',
                    DeviceCheckId.locationServices =>
                      'Location Services is off',
                    DeviceCheckId.systemUpdate => 'System is up to date',
                    DeviceCheckId.paper => 'Pen and paper are ready',
                  },
                  state: confirmed(id) ? CheckState.ok : CheckState.idle,
                ),
          ],
        ),
      ],
    ];
  }
}
