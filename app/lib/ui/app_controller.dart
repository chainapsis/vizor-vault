import 'package:flutter/foundation.dart';

import 'seal_controller.dart';

enum AppStage { welcome, checklist, protection, shell, syntheticReview }

enum AppSection { home, security, settings }

class AppController extends ChangeNotifier {
  AppController(this.signer, {AppStage initialStage = AppStage.welcome})
    : stage = initialStage {
    signer.addListener(_forwardSignerChange);
  }

  final SealController signer;
  AppStage stage;
  AppSection section = AppSection.home;
  final Set<int> _checkedPreparationItems = <int>{};
  int? preparationErrorIndex;
  var _navigationEpoch = 0;
  var _disposed = false;

  bool isPreparationChecked(int index) =>
      _checkedPreparationItems.contains(index);

  bool get preparationComplete => _checkedPreparationItems.length == 4;

  void begin() {
    stage = AppStage.checklist;
    notifyListeners();
  }

  void setPreparationItem(int index, {required bool checked}) {
    if (checked) {
      _checkedPreparationItems.add(index);
      if (preparationErrorIndex == index) preparationErrorIndex = null;
    } else {
      _checkedPreparationItems.remove(index);
    }
    notifyListeners();
  }

  void inspectProtection() {
    if (!preparationComplete) {
      preparationErrorIndex = List.generate(
        4,
        (index) => index,
      ).firstWhere((index) => !_checkedPreparationItems.contains(index));
      notifyListeners();
      return;
    }
    preparationErrorIndex = null;
    stage = AppStage.protection;
    notifyListeners();
  }

  Future<void> runCapabilityProbe() => signer.probe();

  void openLimitedShell() {
    if (signer.capability == null || signer.busy) return;
    section = AppSection.home;
    stage = AppStage.shell;
    notifyListeners();
  }

  void selectSection(AppSection value) {
    section = value;
    notifyListeners();
  }

  void openSyntheticReview() {
    stage = AppStage.syntheticReview;
    notifyListeners();
  }

  Future<void> closeSyntheticReview() async {
    final navigationEpoch = ++_navigationEpoch;
    await signer.cancel();
    if (_disposed || navigationEpoch != _navigationEpoch) return;
    stage = AppStage.shell;
    notifyListeners();
  }

  Future<void> goBack() async {
    switch (stage) {
      case AppStage.welcome:
        return;
      case AppStage.checklist:
        stage = AppStage.welcome;
      case AppStage.protection:
        stage = AppStage.checklist;
      case AppStage.shell:
        stage = AppStage.protection;
      case AppStage.syntheticReview:
        final navigationEpoch = ++_navigationEpoch;
        await signer.cancel();
        if (_disposed || navigationEpoch != _navigationEpoch) return;
        stage = AppStage.shell;
    }
    notifyListeners();
  }

  void _forwardSignerChange() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    ++_navigationEpoch;
    signer.removeListener(_forwardSignerChange);
    super.dispose();
  }
}
