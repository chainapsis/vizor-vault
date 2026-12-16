// Adapted from Nikita’s Vault UI: lib/core/theme/vault_icons.dart.
import 'package:flutter/widgets.dart';

/// Filled Material Symbols Rounded codepoints.
abstract final class VaultIcons {
  static const _symbols = 'MaterialSymbolsRounded';

  /// Visual size for the Material Symbols back chevron.
  static const backSize = 20.0;

  /// Back (iOS-style chevron).
  static const back = IconData(
    0xe2ea,
    fontFamily: _symbols,
    matchTextDirection: true,
  ); // arrow_back_ios_new
  /// Back (Android arrow).
  static const backAndroid = IconData(
    0xe5c4,
    fontFamily: _symbols,
    matchTextDirection: true,
  ); // arrow_back
  static const chevronRight = IconData(
    0xe5cc,
    fontFamily: _symbols,
    matchTextDirection: true,
  ); // chevron_right
  static const contrast = IconData(0xeb37, fontFamily: _symbols); // contrast
  static const check = IconData(0xe668, fontFamily: _symbols); // check
  static const close = IconData(0xe5cd, fontFamily: _symbols); // close
  /// Bare information mark, without a surrounding circle.
  static const infoI = IconData(0xf59b, fontFamily: _symbols); // info_i
  static const more = IconData(0xe5d3, fontFamily: _symbols); // more_horiz
  /// Exclamation mark.
  static const alert = IconData(0xe645, fontFamily: _symbols); // priority_high
  /// Status: done / safe.
  static const okFill = IconData(0xf0be, fontFamily: _symbols); // check_circle
  static const okLine = IconData(0xf0be, fontFamily: _symbols); // check_circle
  /// Status: needs attention.
  static const warnFill = IconData(0xf8b6, fontFamily: _symbols); // error
  static const warnLine = IconData(0xf8b6, fontFamily: _symbols); // error
  static const info = IconData(0xe88e, fontFamily: _symbols); // info
  static const eye = IconData(0xe8f4, fontFamily: _symbols); // visibility
  static const eyeOff = IconData(
    0xe8f5,
    fontFamily: _symbols,
  ); // visibility_off
  static const forbid = IconData(0xf08c, fontFamily: _symbols); // block
  static const key = IconData(0xe73c, fontFamily: _symbols); // key
  static const qrCode = IconData(0xe00a, fontFamily: _symbols); // qr_code_2
  static const screenshotOff = IconData(
    0xf1a8,
    fontFamily: _symbols,
  ); // no_photography
  /// PIN (keypad).
  static const shuffle = IconData(0xe043, fontFamily: _symbols);
  static const pin = IconData(0xe0bc, fontFamily: _symbols); // dialpad
  static const password = IconData(0xf042, fontFamily: _symbols); // password
  static const shield = IconData(0xf013, fontFamily: _symbols); // verified_user

  static const sign = IconData(0xe6d3, fontFamily: _symbols); // ink_pen
  static const history = IconData(0xe889, fontFamily: _symbols);
  static const settings = IconData(0xe8b8, fontFamily: _symbols);
  static const lock = IconData(0xe897, fontFamily: _symbols);
  static const wifi = IconData(0xe63e, fontFamily: _symbols);
  static const wifiOff = IconData(0xe648, fontFamily: _symbols);
  static const wifiAlert = IconData(0xef1b, fontFamily: _symbols);
  static const airplane = IconData(
    0xe195,
    fontFamily: _symbols,
  ); // airplanemode_active
  static const keyboard = IconData(0xe312, fontFamily: _symbols);
  static const keyboardShift = IconData(0xe5d8, fontFamily: _symbols);
  static const keyboardDelete = IconData(0xe14a, fontFamily: _symbols);
  static const delete = IconData(0xe872, fontFamily: _symbols);
  static const rotate = IconData(0xe863, fontFamily: _symbols); // autorenew
  static const vote = IconData(0xe175, fontFamily: _symbols); // how_to_vote
  static const arrowForward = IconData(
    0xe5c8,
    fontFamily: _symbols,
    matchTextDirection: true,
  );
  static const wallet = IconData(
    0xe850,
    fontFamily: _symbols,
  ); // account_balance_wallet
  static const network = IconData(0xe80b, fontFamily: _symbols); // public
  static const experimental = IconData(0xea4b, fontFamily: _symbols); // science
  static const oneTimeAddress = IconData(
    0xf784,
    fontFamily: _symbols,
  ); // counter_1
  static const timer = IconData(0xe425, fontFamily: _symbols);
  static const scan = IconData(0xf206, fontFamily: _symbols); // qr_code_scanner
  static const download = IconData(0xf090, fontFamily: _symbols);
  static const add = IconData(0xe145, fontFamily: _symbols);
  static const layers = IconData(0xe53b, fontFamily: _symbols);
}
