part of 'qr_frame_player.dart';

/// Reserves actual playback-control height before fitting the square QR plate.
/// Encoding, fragments and display admission are unchanged by this layout.
class QrPresentationLayout extends StatelessWidget {
  const QrPresentationLayout({
    super.key,
    required this.plate,
    required this.maxSide,
    this.controls,
  });

  final Widget plate;
  final Widget? controls;
  final double maxSide;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (bounds.hasBoundedHeight) Flexible(child: plate) else plate,
        if (controls case final controls?) ...[
          const SizedBox(height: VaultSpacing.sm),
          Center(
            child: SizedBox(
              width: math.min(maxSide, bounds.maxWidth),
              child: controls,
            ),
          ),
        ],
      ],
    ),
  );
}
