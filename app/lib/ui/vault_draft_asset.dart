import 'package:material_ui/material_ui.dart';

/// Source SVGs and their filters are rendered once by the development renderer.
/// Root dimensions are the export's logical dimensions, not the pixel variant.
class VaultDraftAsset extends StatelessWidget {
  const VaultDraftAsset(this.name, {super.key, this.color});
  final String name;
  final Color? color;
  @override
  Widget build(BuildContext context) {
    final (width, height) = switch (name) {
      'welcome-logo' => (96.7238, 27.8309),
      'home-dial-ticks' => (257.0, 257.0),
      'home-dial-ring' => (159.54, 159.54),
      'home-lock-shackle' => (144.0, 192.0),
      'home-lock-body' => (186.0, 143.278),
      'home-lock-highlight' => (30.0, 6.0),
      'icon-qr' => (40.0, 40.0),
      'icon-cog' => (18.3333, 18.3334),
      'icon-link' => (18.1748, 18.1992),
      'icon-shield-outline' => (20.0, 22.0),
      'icon-cross' => (15.0, 15.0),
      'icon-flashlight-on' => (30.0, 30.0),
      'icon-chevron-left' => (8.17498, 13.6849),
      'how-online-badge' || 'how-offline-badge' => (34.0, 34.0),
      'how-arrow-down' || 'how-arrow-up' => (34.0, 14.7279),
      'ready-outer-circle' => (184.0, 184.0),
      'ready-inner-circle' => (86.0432, 86.0432),
      'ready-shield' => (25.1964, 29.1235),
      _ => throw ArgumentError.value(name, 'name'),
    };
    return Image.asset(
      'assets/figma/$name.webp',
      width: width,
      height: height,
      color: color,
      colorBlendMode: color == null ? null : BlendMode.srcIn,
      excludeFromSemantics: true,
      filterQuality: FilterQuality.high,
    );
  }
}
