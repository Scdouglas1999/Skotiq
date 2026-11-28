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
import '../route_table.dart';

class FileSystemHandlers implements RouteSource {
  @override
  Map<ApiEndpoint, Function> get routes => {
    FileSystemApi.browseDirectories: handleBrowseDirectories,
    FileSystemApi.validateDirectory: handleValidateDirectory,
  };

  final ProviderContainer container;
  final Map<String, String> _environment;

  /// Cached set of canonicalized root paths the caller may browse under.
  /// Recomputed on each request because the user can change save-path /
  /// backup-dir at runtime; the per-request cost is one stat call per root.
  FileSystemHandlers(this.container, {Map<String, String>? environment})
    : _environment = environment ?? Platform.environment;

  LoggingService get _logger => container.read(loggingServiceProvider);

  void _logInfo(String message) =>
      _logger.info(message, source: 'FileSystemHandlers');
  void _logError(String message) =>
      _logger.error(message, source: 'FileSystemHandlers');

  /// Returns the canonical host path when [requestedPath] is contained by one
  /// of Skotiq's configured filesystem roots, otherwise returns null.
  ///
  /// Non-browsing endpoints that accept a host path use this at the operation
  /// boundary so callers cannot bypass `/api/files/validate`. Canonicalizing
  /// also resolves existing symlink components before the path is used.
  Future<String?> canonicalizeAllowedPath(String requestedPath) async {
    final roots = await _resolveBrowseRoots();
    final canonicalPath = await _canonicalize(requestedPath);
    return _isPathUnderAnyRoot(canonicalPath, roots) ? canonicalPath : null;
  }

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
      final roots = await _resolveBrowseRoots();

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
      final canonicalRequested = await _canonicalize(directory.path);
      final allowed = _isPathUnderAnyRoot(canonicalRequested, roots);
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
          _isPathUnderAnyRoot(parentCanonical, roots);
      // Listed children must each be canonicalized + checked. A symlink in an
      // allowed root that targets /etc must not let the caller hop out.
      final children = <RemoteDirectoryEntry>[];
      for (final entry in entries) {
        final childCanonical = await _canonicalize(entry.path);
        if (!_isPathUnderAnyRoot(childCanonical, roots)) {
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

  /// The check `POST /api/files/validate` answers. Other host handlers that
  /// accept a folder before writing there call this rather than growing a
  /// second allow-list.
  Future<({int statusCode, HostDirectoryVerdict verdict})> checkHostDirectory(
    String path, {
    required bool mustExist,
    required bool mustBeWritable,
    bool create = false,
  }) async {
    if (path.trim().isEmpty) {
      return (
        statusCode: 200,
        verdict: const HostDirectoryVerdict.refused('Path is required'),
      );
    }

    final directory = Directory(path);

    // Containment. Like the sibling /api/files/browse, validate must never
    // stat or write-probe a path outside the allow-listed roots — otherwise it
    // doubles as a filesystem existence/writability oracle that creates a
    // probe file at an arbitrary path. Canonicalize and reject out-of-root
    // paths with the same `path_not_allowed` 403 browse uses, BEFORE any
    // exists()/write-probe runs. Legitimate not-yet-created save paths under a
    // root canonicalize to a normalized absolute path that still resolves under
    // the root, so in-root validation (including new sub-directories) is
    // unaffected.
    // The host's own configured folders are answerable even before they
    // exist: a linked client asks whether this host's capture folder is there,
    // and "not there yet" is the answer, not a refusal.
    final roots = [
      ...await _resolveBrowseRoots(),
      ...await _configuredFolders(),
    ];
    final canonicalRequested = await _canonicalize(directory.path);
    if (!_isPathUnderAnyRoot(canonicalRequested, roots)) {
      _logError(
        '[API] Validate rejected: $canonicalRequested is not under any '
        'allow-listed root (${roots.map((r) => r.canonicalPath).join(", ")})',
      );
      // Unlike browse, the refusal does not list the roots: validate answers
      // about the one folder it was asked about.
      return (
        statusCode: 403,
        verdict: const HostDirectoryVerdict.refused(
          'The imaging host lets a linked computer use only folders inside '
          'its Documents, backup, capture, sequence and log folders, and '
          'any added with SKOTIQ_BROWSE_ROOTS.',
        ),
      );
    }

    // A linked phone has no other way to make the folder it picks: create it
    // here, inside the same allow-listed roots, when asked.
    if (create && !await directory.exists()) {
      try {
        await directory.create(recursive: true);
      } catch (e) {
        _logError('[API] Validate could not create $canonicalRequested: $e');
        return (
          statusCode: 200,
          verdict: const HostDirectoryVerdict.refused(
            'The imaging host could not create that folder.',
          ),
        );
      }
    }

    final exists = await directory.exists();
    final writable =
        exists && (!mustBeWritable || await _isWritable(directory));
    final valid = (!mustExist || exists) && (!mustBeWritable || writable);

    return (
      statusCode: 200,
      verdict: HostDirectoryVerdict(
        valid: valid,
        exists: exists,
        writable: writable,
        normalizedPath: canonicalRequested,
      ),
    );
  }

  Future<Response> handleValidateDirectory(Request request) async {
    _logInfo('[API] POST /api/files/validate');

    final payload = await readJsonObject(request);
    final path = optionalString(payload, 'path', allowEmpty: true) ?? '';
    final mustExist = optionalBool(payload, 'mustExist') ?? false;
    final mustBeWritable = optionalBool(payload, 'mustBeWritable') ?? false;
    final create = optionalBool(payload, 'create') == true;
    final verdict = await checkHostDirectory(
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

  /// Allow-listed roots the caller may browse under.
  ///
  /// Without this restriction the admin-scoped endpoint accepts an arbitrary
  /// `?path=` and lists the whole readable filesystem, which is
  /// far more than the dashboard needs (it only ever points the user at the
  /// image save dir, sequences dir, logs dir, and backups dir). The roots are
  /// computed from the same settings/services the GUI uses, so the headless
  /// surface tracks user configuration. Any root that fails to resolve (e.g.
  /// the user has never set imageOutputPath) is dropped silently; we still
  /// always include the user's Documents dir and the platform-default backup
  /// dir so there is always at least one navigable root.
  Future<List<_BrowseRoot>> _resolveBrowseRoots() async {
    final roots = <_BrowseRoot>[];
    final seen = <String>{};

    Future<void> add(String label, String? rawPath) async {
      if (rawPath == null || rawPath.trim().isEmpty) return;
      final dir = Directory(rawPath);
      if (!await dir.exists()) return;
      final canonical = await _canonicalize(rawPath);
      // Why: Windows is case-insensitive; lower-case the dedupe key so
      // "C:\Users\X" and "c:\users\x" don't both appear.
      final key = Platform.isWindows ? canonical.toLowerCase() : canonical;
      if (seen.add(key)) {
        roots.add(_BrowseRoot(label: label, canonicalPath: canonical));
      }
    }

    // 1. User Documents — always available, anchors a sensible default.
    try {
      final docs = await resolveSkotiqDocumentsDirectory();
      await add('Documents', docs.path);
    } on Object catch (e, stackTrace) {
      // Why: resolveSkotiqDocumentsDirectory can fail under unusual
      // platform conditions (e.g. sandboxed CI without HOME); we keep the
      // method best-effort because other roots may still resolve. Log the
      // detail so operators can diagnose the no-roots case.
      _logger.warning(
        'resolveSkotiqDocumentsDirectory failed: $e',
        source: 'FileSystemHandlers',
        fields: {'stack': stackTrace.toString()},
      );
    }

    // 2. Default backup directory used by BackupService.
    try {
      final backupService = container.read(backupServiceProvider);
      final backupDir = await backupService.getBackupDirectory();
      await add('Backups', backupDir.path);
    } on Object catch (e, stackTrace) {
      // Why: BackupService not yet initialised in this isolate — skip; the
      // Documents root covers the parent dir. Logged at warning so operators
      // can spot misconfiguration if the backups root is missing.
      _logger.warning(
        'BackupService.getBackupDirectory failed: $e',
        source: 'FileSystemHandlers',
        fields: {'stack': stackTrace.toString()},
      );
    }

    // 3. Configured image output directory (the primary "where new captures
    //    land" location, set in Settings → Output).
    final settings = container.read(appSettingsProvider).valueOrNull;
    await add('Image Output', settings?.imageOutputPath);
    await add('Sequences', settings?.sequencesPath);
    await add('Logs', settings?.logsPath);

    // 4. Deployment-defined roots for headless appliances. This is the
    // systemd/Docker escape hatch for paths such as /captures or
    // /mnt/captures that may not live under Documents or app state but still
    // need to be selectable from an Android tablet or browser dashboard.
    for (final root in _parseBrowseRootsEnv(_environment)) {
      await add(root.label, root.path);
    }

    return roots;
  }

  /// The folders this host's settings name (captures, sequences, logs),
  /// whether or not they exist yet.
  Future<List<_BrowseRoot>> _configuredFolders() async {
    final settings = container.read(appSettingsProvider).valueOrNull;
    return [
      for (final (label, path) in [
        ('Image Output', settings?.imageOutputPath),
        ('Sequences', settings?.sequencesPath),
        ('Logs', settings?.logsPath),
      ])
        if (path != null && path.trim().isNotEmpty)
          _BrowseRoot(label: label, canonicalPath: await _canonicalize(path)),
    ];
  }

  List<_ConfiguredBrowseRoot> _parseBrowseRootsEnv(
    Map<String, String> environment,
  ) {
    final raw = environment['SKOTIQ_BROWSE_ROOTS']?.trim();
    if (raw == null || raw.isEmpty) return const [];

    return raw
        .split(';')
        .map((entry) => entry.trim())
        .where((entry) => entry.isNotEmpty)
        .map((entry) {
          final separator = entry.indexOf('=');
          if (separator <= 0) {
            return _ConfiguredBrowseRoot(label: 'Configured Root', path: entry);
          }
          final label = entry.substring(0, separator).trim();
          final path = entry.substring(separator + 1).trim();
          return _ConfiguredBrowseRoot(
            label: label.isEmpty ? 'Configured Root' : label,
            path: path,
          );
        })
        .where((root) => root.path.isNotEmpty)
        .toList(growable: false);
  }

  /// Returns true iff [path] is the same as or a descendant of any root.
  ///
  /// Comparison is case-insensitive on Windows. Both inputs MUST already be
  /// canonical (resolved + normalized) — that is the caller's job.
  bool _isPathUnderAnyRoot(String canonicalPath, List<_BrowseRoot> roots) {
    for (final root in roots) {
      final rootPath = root.canonicalPath;
      final a = Platform.isWindows
          ? canonicalPath.toLowerCase()
          : canonicalPath;
      final b = Platform.isWindows ? rootPath.toLowerCase() : rootPath;
      if (a == b) return true;
      // Append a separator before the prefix check so "/foo/bar" doesn't
      // erroneously match a root of "/foo/ba".
      final bWithSep = b.endsWith(p.separator) ? b : '$b${p.separator}';
      if (a.startsWith(bWithSep)) return true;
    }
    return false;
  }

  /// Resolve a path through symlinks and `..` segments. Falls back to a
  /// normalized absolute path when the path doesn't exist on disk yet
  /// (Directory.resolveSymbolicLinks requires existence).
  Future<String> _canonicalize(String path) async {
    final dir = Directory(path);
    try {
      return await dir.resolveSymbolicLinks();
    } on FileSystemException {
      // The full path doesn't exist yet, so resolveSymbolicLinks can't run on
      // it. Resolve the deepest ANCESTOR that does exist — that forces symlink
      // resolution on every existing component, including an in-root symlink
      // that points outside the allow-listed roots — then re-append the
      // not-yet-created tail. A plain normalize here would leave intermediate
      // symlinks unresolved, letting "<root>/symlink-to-outside/newfile" pass
      // containment and turn validate into an existence/write-probe oracle
      // for arbitrary out-of-root paths. We do not log: a configured-but-
      // missing path is a normal user state, not an error.
      final absolute = p.normalize(dir.absolute.path);
      final tail = <String>[p.basename(absolute)];
      var ancestor = p.dirname(absolute);
      while (ancestor != p.dirname(ancestor)) {
        try {
          final resolvedAncestor = await Directory(
            ancestor,
          ).resolveSymbolicLinks();
          return p.normalize(p.joinAll([resolvedAncestor, ...tail.reversed]));
        } on FileSystemException {
          tail.add(p.basename(ancestor));
          ancestor = p.dirname(ancestor);
        }
      }
      // No existing ancestor (e.g. a missing drive root) — best effort.
      return absolute;
    }
  }

  Future<bool> _isWritable(Directory directory) async {
    File? tempFile;
    try {
      tempFile = await File(
        p.join(
          directory.path,
          '.skotiq_write_test_${DateTime.now().microsecondsSinceEpoch}',
        ),
      ).create();
      return true;
    } on FileSystemException {
      // Why: failure here means "not writable" — that's the whole point of
      // the probe. We surface a structured `writable: false` to the caller.
      return false;
    } finally {
      if (tempFile != null) {
        try {
          await tempFile.delete();
        } on FileSystemException {
          // Why: best-effort cleanup of the probe file. Failure to delete a
          // temp file doesn't change the writable signal we just computed,
          // so we deliberately swallow it.
        }
      }
    }
  }
}

/// Single entry in the browse allow-list.
class _BrowseRoot {
  final String label;
  final String canonicalPath;

  const _BrowseRoot({required this.label, required this.canonicalPath});
}

class _ConfiguredBrowseRoot {
  final String label;
  final String path;

  const _ConfiguredBrowseRoot({required this.label, required this.path});
}
