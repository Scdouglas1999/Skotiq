// Log export scope and default export directory.
part of '../log_viewer.dart';

/// What a log export covers.
enum LogExportScope {
  /// Only the entries the viewer is currently showing, after its filters.
  visible,

  /// Every retained on-disk log file plus the in-memory Dart entries.
  fullHistory,
}

/// Where the log export's save dialog opens: `exports/`, the directory every
/// other in-app export uses.
final logExportDirectoryProvider = FutureProvider.autoDispose<String?>(
  (ref) => defaultLogExportDirectory(),
);

/// The directory the app's other exports go to, created on demand.
///
/// Returns null when it cannot be resolved or created, which leaves the save
/// dialog at its own default rather than failing the export.
Future<String?> defaultLogExportDirectory() async {
  try {
    return (await resolveSkotiqExportsDirectory()).path;
  } on Exception {
    return null;
  }
}
