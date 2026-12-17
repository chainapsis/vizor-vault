import '../../../core/copy/screen_copy.dart';
import '../../../core/review/native_signing_round_review.dart';

String pqOutputKindLabel(NativePqTransparentOutputKind kind) => switch (kind) {
  NativePqTransparentOutputKind.ephemeral => ScreenCopy.transparentYours,
  NativePqTransparentOutputKind.quantumSafe => ScreenCopy.quantumSafeAddress,
  NativePqTransparentOutputKind.transparent => ScreenCopy.transparentAddress,
  NativePqTransparentOutputKind.shielded => ScreenCopy.shieldedYours,
  NativePqTransparentOutputKind.shieldedPayment => ScreenCopy.shieldedAddress,
  NativePqTransparentOutputKind.transparentChange =>
    ScreenCopy.transparentYours,
};
