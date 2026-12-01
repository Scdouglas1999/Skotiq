import 'package:skotiq_core/models.dart';

/// Whether closing the window would leave equipment work going.
bool appCloseHasActiveOperations({
  required bool sequenceOwnsHardware,
  required bool sessionBusy,
  required Phd2State guider,
  required bool cameraBusy,
  required bool mountBusy,
  required bool flatWizardBusy,
  required bool autofocusBusy,
}) {
  return sequenceOwnsHardware ||
      sessionBusy ||
      guider.inGuideSession ||
      cameraBusy ||
      mountBusy ||
      flatWizardBusy ||
      autofocusBusy;
}

/// An unavailable close preference is not an opt-out. When hardware is active,
/// only a successfully loaded, explicit `false` may bypass confirmation.
bool appCloseShouldConfirm({
  required bool hasActiveOperations,
  required bool? confirmBeforeClosing,
}) {
  return hasActiveOperations && confirmBeforeClosing != false;
}
