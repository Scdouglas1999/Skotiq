/// Whether a capture folder has been chosen. A blank path is none: every frame
/// would fail to save.
bool captureFolderIsSet(String? folder) =>
    folder != null && folder.trim().isNotEmpty;

/// The capture folder as a run would find it: the one readiness rule that first
/// run, onboarding, readiness and the Night Control checklist read.
enum CaptureFolderReadiness {
  /// No folder chosen.
  notSet,

  /// Chosen, but the imaging computer does not have it: a drive that is not
  /// mounted, or a folder removed since. A run refuses to start.
  notOnHost,

  /// Chosen, and not known to be missing.
  ready;

  static CaptureFolderReadiness of(
    String? folder, {
    bool missingOnHost = false,
  }) {
    if (!captureFolderIsSet(folder)) return notSet;
    return missingOnHost ? notOnHost : ready;
  }
}
