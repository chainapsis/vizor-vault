import 'package:material_ui/material_ui.dart';

import '../../../core/native/biometric_confirmation.dart';
import '../../../core/design/widgets/task_components.dart' show showVaultSheet;
import '../../../core/design/widgets/vault_sheet.dart' show VaultSheetContents;
import '../../../core/design/widgets/vault_button.dart';

/// Answers only this native confirmation, over the existing Unlock method page.
Future<bool> showBiometricConfirmation(
  BuildContext context,
  BiometricConfirmation confirmation,
) async {
  if (!context.mounted || !confirmation.isCurrent) return false;
  final navigator = Navigator.of(context);
  ModalRoute<bool>? route;
  var cancellationQueued = false;
  void retireObsoleteSheet() {
    if (confirmation.isCurrent || cancellationQueued) return;
    cancellationQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final obsolete = route;
      if (obsolete != null &&
          navigator.mounted &&
          identical(obsolete.navigator, navigator)) {
        navigator.removeRoute(obsolete, false);
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  confirmation.addListener(retireObsoleteSheet);
  try {
    final sheet = showVaultSheet<bool>(
      context,
      closeResult: false,
      builder: (sheetContext, onClose) {
        route = ModalRoute.of<bool>(sheetContext);
        retireObsoleteSheet();
        return ListenableBuilder(
          listenable: confirmation,
          builder: (context, _) => VaultSheetContents(
            title: confirmation.title,
            closeLabel: 'Cancel',
            onClose: onClose,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(confirmation.detail),
                const SizedBox(height: 24),
                VaultButton(
                  label: confirmation.action,
                  onPressed: confirmation.isCurrent
                      ? () {
                          if (confirmation.isCurrent &&
                              route?.isCurrent == true) {
                            navigator.pop(true);
                          }
                        }
                      : null,
                ),
                const SizedBox(height: 10),
                VaultButton.secondary(label: 'Cancel', onPressed: onClose),
              ],
            ),
          ),
        );
      },
    );
    final accepted = await Future.any<bool?>([sheet, confirmation.cancelled]);
    return accepted == true && confirmation.isCurrent;
  } finally {
    confirmation.removeListener(retireObsoleteSheet);
  }
}
