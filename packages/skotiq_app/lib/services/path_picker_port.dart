import 'package:file_selector/file_selector.dart' as file_selector;
import 'package:file_selector/file_selector.dart' show XFile, XTypeGroup;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/utils.dart' as core show chooseExportTarget;
import 'package:skotiq_core/utils.dart' show ExportTarget;

/// The choosers for files and folders on this computer. Every screen that asks
/// the operator for a local path goes through [pathPickerProvider], so a
/// widget test answers the one port instead of a platform dialog.
abstract interface class PathPicker {
  /// One existing file, or null when the operator cancels.
  Future<XFile?> openFile({
    List<XTypeGroup> acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  });

  /// Any number of existing files; empty when the operator cancels.
  Future<List<XFile>> openFiles({List<XTypeGroup> acceptedTypeGroups});

  /// One folder, or null when the operator cancels.
  Future<String?> getDirectoryPath({
    String? initialDirectory,
    String? confirmButtonText,
  });

  /// Where a new file is written: a save dialog on desktop, a sandbox path
  /// finished with the share sheet on a phone. Null when the operator cancels.
  Future<ExportTarget?> chooseExportTarget({
    required String suggestedName,
    List<XTypeGroup> acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  });
}

/// The platform's own dialogs.
class PlatformPathPicker implements PathPicker {
  const PlatformPathPicker();

  @override
  Future<XFile?> openFile({
    List<XTypeGroup> acceptedTypeGroups = const [],
    String? initialDirectory,
    String? confirmButtonText,
  }) =>
      file_selector.openFile(
        acceptedTypeGroups: acceptedTypeGroups,
        initialDirectory: initialDirectory,
        confirmButtonText: confirmButtonText,
      );

  @override
  Future<List<XFile>> openFiles({
    List<XTypeGroup> acceptedTypeGroups = const [],
  }) =>
      file_selector.openFiles(acceptedTypeGroups: acceptedTypeGroups);

  @override
  Future<String?> getDirectoryPath({
    String? initialDirectory,
    String? confirmButtonText,
  }) =>
      file_selector.getDirectoryPath(
        initialDirectory: initialDirectory,
        confirmButtonText: confirmButtonText,
      );

  @override
  Future<ExportTarget?> chooseExportTarget({
    required String suggestedName,
    List<XTypeGroup> acceptedTypeGroups = const [],
    String? initialDirectory,
    String? confirmButtonText,
  }) =>
      core.chooseExportTarget(
        suggestedName: suggestedName,
        acceptedTypeGroups: acceptedTypeGroups,
        initialDirectory: initialDirectory,
        confirmButtonText: confirmButtonText,
      );
}

final pathPickerProvider =
    Provider<PathPicker>((ref) => const PlatformPathPicker());

extension PathPickerExportPath on PathPicker {
  /// [PathPicker.chooseExportTarget] offering [extensions] as one type group
  /// named by them (`PNG / JPG`), answered as the chosen path.
  Future<String?> chooseExportPath({
    required String suggestedName,
    required List<String> extensions,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    final target = await chooseExportTarget(
      suggestedName: suggestedName,
      acceptedTypeGroups: [
        XTypeGroup(
          label: extensions.map((e) => e.toUpperCase()).join(' / '),
          extensions: extensions,
        ),
      ],
      initialDirectory: initialDirectory,
      confirmButtonText: confirmButtonText,
    );
    return target?.path;
  }
}
