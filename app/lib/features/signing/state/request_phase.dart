/// Presentation phases shared by signing, scan and response views.
enum RequestPhase {
  idle,
  permission,
  authenticating,
  scanning,
  verifying,
  reviewing,
  authorizing,
  responded,
  handoff,
  closing,
  blocked,
}
