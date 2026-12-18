import 'package:material_ui/material_ui.dart';

import 'core/native/native_client.dart';
import 'core/native/presentation_preferences_client.dart';
import 'app/error_reporting.dart';
import 'app/vault_controller.dart';
import 'app/app.dart';
import 'features/wallet/screens/wallet_entry_public_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  installVaultErrorHandlers();
  runApp(
    VaultApp(
      controller: VaultController(PlatformCapabilityClient()),
      accountDisplayNameStore: PlatformAccountDisplayNameClient(),
      coverMarkReady: WalletEntryPublicScreen.prepareMark(),
    ),
  );
}
