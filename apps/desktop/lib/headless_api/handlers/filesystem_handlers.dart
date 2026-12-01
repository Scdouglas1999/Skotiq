import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/models.dart' show FrameFiles;
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/utils.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart';

import '../response_helpers.dart';
import '../validation.dart';
import 'package:skotiq_remote_protocol/wire.dart';
import '../allowed_roots.dart';
import '../route_table.dart';

class FileSystemHandlers implements RouteSource {
  @override
  Map<ApiEndpoint, Function> get routes => {
    FileSystemApi.browseDirectories: handleBrowseDirectories,
    FileSystemApi.validateDirectory: handleValidateDirectory,
  };

  final ProviderContainer container;

  /// The allowed roots, recomputed on each request because the user can
  /// change the save path or backup folder at runtime.
  final AllowedRoots _paths;

  FileSystemHandlers(this.container, {Map<String, String>? environment})
    : _paths = AllowedRoots(container, environment: environment);

  LoggingService get _logger => container.read(loggingServiceProvider);

  void _logInfo(String message) =>
      _logger.info(message, source: 'FileSystemHandlers');
  void _logError(String message) =>
      _logger.error(message, source: 'FileSystemHandlers');

  Future<Response> handleBrowseDirectories(Request request) async {
    final requestedPath = request.url.queryParameters['path'];
    // `files=frames` also lists the frame files in the folder, for a file
    // picker on a linked client. The host decides which files those are.
    final fileKind = request.url.queryParameters['files'];
    if (fileKind != null && fileKind != 'frames') {
      throw BadRequestError(
        field: 'files',
        expected: '"frames"',
        message: 'files must be "frames", got "$fileKind"',
      );
    }
    final bool listFrames = fileKind == 'frames';

    try {
      // Compute the allow-listed roots once per request. Roots that don't
      // exist on disk are dropped (we can't canonicalize a non-existent path).
      final roots = await _paths.browseRoots();

      if (requestedPath == null || requestedPath.trim().isEmpty) {
        // Top-level listing: return only the allow-listed roots so the caller
        // cannot enumerate the full filesystem via a single empty-path request.
        return jsonOk(
          RemoteDirectoryListing(
            currentPath: null,
            parentPath: null,
            directories: [
              for (final root in roots)
                RemoteDirectoryEntry(
                  name: root.label,
                  path: root.canonicalPath,
                ),
            ],
          ).toJson(),
        );
      }

      // Canonicalize and enforce the allow-list BEFORE probing Directory.exists()
      // so callers cannot use 404 vs 403 responses as an existence oracle for
      // paths outside the configured browse roots.
      final directory = Directory(requestedPath);
      final canonicalRequested = await _paths.canonicalize(directory.path);
      final allowed = _paths.isUnderAnyRoot(canonicalRequested, roots);
      if (!allowed) {
        _logError(
          '[API] Browse rejected: $canonicalRequested is not under any '
          'allow-listed root (${roots.map((r) => r.canonicalPath).join(", ")})',
        );
        return jsonForbidden({
          'error': 'path_not_allowed',
          'message':
              'The requested path is not under an allow-listed browse root',
          'allowedRoots': roots
              .map((r) => {'name': r.label, 'path': r.canonicalPath})
              .toList(),
        });
      }

      final exists = await directory.exists();
      if (!exists) {
        return jsonNotFound({'error': 'Directory not found'});
      }

      final listed = await directory.list(followLinks: false).toList();
      int byName(FileSystemEntity a, FileSystemEntity b) => p
          .basename(a.path)
          .toLowerCase()
          .compareTo(p.basename(b.path).toLowerCase());
      final entries = listed.whereType<Directory>().toList()..sort(byName);
      // A link is never listed as a file: its target may be anywhere.
      final frameFiles = listFrames
          ? (listed
                .whereType<File>()
                .where((file) => FrameFiles.isFrame(file.path))
                .toList()
              ..sort(byName))
          : const <File>[];

      // Use the canonicalized path so the client sees the same shape we
      // verified against the allow-list, not whatever they passed in.
      final normalizedPath = canonicalRequested;
      final parentCanonical = p.dirname(normalizedPath);
      // Parent only exposed if it's also under an allow-listed root — prevents
      // a "browse up out of the allow-list" hop after reaching an allowed dir.
      final parentAllowed =
          parentCanonical != normalizedPath &&
          _paths.isUnderAnyRoot(parentCanonical, roots);
      // Listed children must each be canonicalized + checked. A symlink in an
      // allowed root that targets /etc must not let the caller hop out.
      final children = <RemoteDirectoryEntry>[];
      for (final entry in entries) {
        final childCanonical = await _paths.canonicalize(entry.path);
        if (!_paths.isUnderAnyRoot(childCanonical, roots)) {
          continue;
        }
        children.add(
          RemoteDirectoryEntry(
            name: p.basename(entry.path),
            path: childCanonical,
          ),
        );
      }

      return jsonOk(
        RemoteDirectoryListing(
          currentPath: normalizedPath,
          parentPath: parentAllowed ? parentCanonical : null,
          directories: children,
          files: [
            for (final file in frameFiles)
              RemoteDirectoryEntry(
                name: p.basename(file.path),
                path: p.join(normalizedPath, p.basename(file.path)),
              ),
          ],
        ).toJson(),
      );
    } catch (e) {
      _logError('[API] Browse directories error: $e');
      return jsonInternalServerError({'error': 'internal_error'});
    }
  }

  Future<Response> handleValidateDirectory(Request request) async {
    _logInfo('[API] POST /api/files/validate');

    final payload = await readJsonObject(request);
    final path = optionalString(payload, 'path', allowEmpty: true) ?? '';
    final mustExist = optionalBool(payload, 'mustExist') ?? false;
    final mustBeWritable = optionalBool(payload, 'mustBeWritable') ?? false;
    final create = optionalBool(payload, 'create') == true;
    final verdict = await _paths.checkHostDirectory(
      path,
      mustExist: mustExist,
      mustBeWritable: mustBeWritable,
      create: create,
    );
    final body = verdict.verdict.toJson();
    if (verdict.statusCode == 403) {
      // The refusal carries its code beside the verdict's flags.
      return jsonForbidden({
        ...body,
        'error': 'path_not_allowed',
        'message': verdict.verdict.error,
      });
    }
    return jsonOk(body);
  }
}
