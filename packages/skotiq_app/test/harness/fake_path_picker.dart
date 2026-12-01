import 'package:file_selector/file_selector.dart' show XFile, XTypeGroup;
import 'package:skotiq_app/services/path_picker_port.dart';
import 'package:skotiq_core/utils.dart' show ExportTarget;

/// One question a screen asked the [PathPicker].
class PathPickRequest {
  const PathPickRequest({
    required this.kind,
    this.suggestedName,
    this.acceptedTypeGroups = const [],
    this.initialDirectory,
    this.confirmButtonText,
  });

  /// `openFile`, `openFiles`, `getDirectoryPath` or `chooseExportTarget`.
  final String kind;
  final String? suggestedName;
  final List<XTypeGroup> acceptedTypeGroups;
  final String? initialDirectory;
  final String? confirmButtonText;

  /// Every extension the request offers, in order.
  List<String> get extensions => [
        for (final group in acceptedTypeGroups) ...?group.extensions,
      ];

  /// The label of every offered type group, in order.
  List<String?> get typeLabels => [
        for (final group in acceptedTypeGroups) group.label,
      ];
}

typedef FileAnswer = Future<XFile?> Function(PathPickRequest request);
typedef FilesAnswer = Future<List<XFile>> Function(PathPickRequest request);
typedef DirectoryAnswer = Future<String?> Function(PathPickRequest request);
typedef ExportAnswer = Future<ExportTarget?> Function(PathPickRequest request);

/// A [PathPicker] that answers from the callbacks a test gives it (cancel
/// when none is given) and records every request in [requests].
class FakePathPicker implements PathPicker {
  FakePathPicker({
    this.onOpenFile,
    this.onOpenFiles,
    this.onDirectory,
    this.onExportTarget,
  });

  /// Answers every save request with a desktop path at [path].
  FakePathPicker.exportTo(String? path)
      : this(
          onExportTarget: (_) async => path == null
              ? null
              : ExportTarget(path: path, needsShareSheet: false),
        );

  /// Answers every save request with the suggested name in the folder the
  /// request offers.
  FakePathPicker.exportIntoOfferedFolder()
      : this(
          onExportTarget: (request) async => ExportTarget(
            path: '${request.initialDirectory}/${request.suggestedName}',
            needsShareSheet: false,
          ),
        );

  /// Answers every open request with [file].
  FakePathPicker.opening(XFile? file) : this(onOpenFile: (_) async => file);

  FileAnswer? onOpenFile;
  FilesAnswer? onOpenFiles;
  DirectoryAnswer? onDirectory;
  ExportAnswer? onExportTarget;

  final List<PathPickRequest> requests = [];

  PathPickRequest? get lastRequest => requests.isEmpty ? null : requests.last;

  @override
  Future<XFile?> openFile({
    List<XTypeGroup> acceptedTypeGroups = const [],
    String? initialDirectory,
    String? confirmButtonText,
  }) {
    final request = PathPickRequest(
      kind: 'openFile',
      acceptedTypeGroups: acceptedTypeGroups,
      initialDirectory: initialDirectory,
      confirmButtonText: confirmButtonText,
    );
    requests.add(request);
    return onOpenFile?.call(request) ?? Future<XFile?>.value();
  }

  @override
  Future<List<XFile>> openFiles({
    List<XTypeGroup> acceptedTypeGroups = const [],
  }) {
    final request = PathPickRequest(
      kind: 'openFiles',
      acceptedTypeGroups: acceptedTypeGroups,
    );
    requests.add(request);
    return onOpenFiles?.call(request) ?? Future.value(const <XFile>[]);
  }

  @override
  Future<String?> getDirectoryPath({
    String? initialDirectory,
    String? confirmButtonText,
  }) {
    final request = PathPickRequest(
      kind: 'getDirectoryPath',
      initialDirectory: initialDirectory,
      confirmButtonText: confirmButtonText,
    );
    requests.add(request);
    return onDirectory?.call(request) ?? Future<String?>.value();
  }

  @override
  Future<ExportTarget?> chooseExportTarget({
    required String suggestedName,
    List<XTypeGroup> acceptedTypeGroups = const [],
    String? initialDirectory,
    String? confirmButtonText,
  }) {
    final request = PathPickRequest(
      kind: 'chooseExportTarget',
      suggestedName: suggestedName,
      acceptedTypeGroups: acceptedTypeGroups,
      initialDirectory: initialDirectory,
      confirmButtonText: confirmButtonText,
    );
    requests.add(request);
    return onExportTarget?.call(request) ?? Future<ExportTarget?>.value();
  }
}
