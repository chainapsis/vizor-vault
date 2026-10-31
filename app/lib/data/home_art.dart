/// Approved, app-local artwork identifiers and cover alignment.
/// Coordinates are direct Flutter Alignment y values, not fractions.
enum HomeArt {
  letter(homeAlignmentY: 0.0, scanAlignmentY: 0.3),
  ronin(homeAlignmentY: 0.0, scanAlignmentY: -0.3),
  dragon(homeAlignmentY: 0.0, scanAlignmentY: 0.08),
  warden(homeAlignmentY: -0.2, scanAlignmentY: -0.38),
  seer(homeAlignmentY: -0.4, scanAlignmentY: -0.5),
  camp(homeAlignmentY: -0.2, scanAlignmentY: -0.26),
  stamp(homeAlignmentY: -1.0, scanAlignmentY: 0.3);

  const HomeArt({required this.homeAlignmentY, required this.scanAlignmentY});
  static const defaultValue = HomeArt.letter;
  final double homeAlignmentY;
  final double scanAlignmentY;
  String get homeAsset => 'assets/artwork/home/home_$name.webp';
  String get scanAsset => 'assets/artwork/home/scan_$name.webp';
}
