/// Files and folders on the host: the folders a client may pick
/// (`GET /api/files/browse`), the host's answer about one folder
/// (`POST /api/files/validate`) and the log files it may download
/// (`GET /api/logs`).
library;

import '../wire_time.dart';

/// One folder: its display [name] and the host [path] to send back.
class RemoteDirectoryEntry {
  final String name;
  final String path;

  const RemoteDirectoryEntry({required this.name, required this.path});

  factory RemoteDirectoryEntry.fromJson(Map<String, dynamic> json) {
    // Tolerate a non-string name/path (older/buggy host, truncated frame)
    // rather than throwing on the `as String` cast — a malformed entry must
    // not abort the whole listing parse.
    return RemoteDirectoryEntry(
      name: json['name'] is String ? json['name'] as String : '',
      path: json['path'] is String ? json['path'] as String : '',
    );
  }

  Map<String, dynamic> toJson() => {'name': name, 'path': path};
}

/// The host's answer about one folder (`POST /api/files/validate`).
class HostDirectoryVerdict {
  /// The folder passed every check that was asked for.
  final bool valid;
  final bool exists;
  final bool writable;

  /// Why the host refused the folder, in its words.
  final String? error;

  /// The host's canonical form of the folder, set when it checked one.
  final String? normalizedPath;

  const HostDirectoryVerdict({
    required this.valid,
    required this.exists,
    required this.writable,
    this.error,
    this.normalizedPath,
  });

  /// A refusal before the host looked at the folder.
  const HostDirectoryVerdict.refused(String this.error)
    : valid = false,
      exists = false,
      writable = false,
      normalizedPath = null;

  factory HostDirectoryVerdict.fromJson(Map<String, dynamic> json) {
    final error = json['error'];
    final normalized = json['normalizedPath'];
    return HostDirectoryVerdict(
      valid: json['valid'] == true,
      exists: json['exists'] == true,
      writable: json['writable'] == true,
      error: error is String ? error : null,
      normalizedPath: normalized is String ? normalized : null,
    );
  }

  Map<String, dynamic> toJson() => {
    'valid': valid,
    'exists': exists,
    'writable': writable,
    if (error != null) 'error': error,
    if (normalizedPath != null) 'normalizedPath': normalizedPath,
  };

  /// The host's reason, or null when it gave none.
  String? get reason {
    final text = error?.trim();
    return text == null || text.isEmpty ? null : text;
  }

  /// The folder to keep: the host's canonical form, else [requested].
  String pathOr(String requested) {
    final normalized = normalizedPath?.trim();
    return normalized == null || normalized.isEmpty ? requested : normalized;
  }
}

class RemoteDirectoryListing {
  final String? currentPath;
  final String? parentPath;
  final List<RemoteDirectoryEntry> directories;

  /// The frame files in the folder, when the browse asked for them: what a
  /// file picker on a linked client chooses from.
  final List<RemoteDirectoryEntry> files;

  const RemoteDirectoryListing({
    required this.currentPath,
    required this.parentPath,
    required this.directories,
    this.files = const [],
  });

  factory RemoteDirectoryListing.fromJson(Map<String, dynamic> json) {
    // Parse defensively: skip entries that are not JSON objects (a lazy
    // `.cast<Map<String, dynamic>>()` would instead throw at iteration time
    // on the first bad element and drop the entire browse response). Non-list
    // `directories`, a numeric `currentPath`, etc. degrade to empty/null so a
    // partially-malformed frame still renders the well-formed folders. Root
    // listings legitimately carry a null `currentPath`/`parentPath`.
    return RemoteDirectoryListing(
      currentPath: json['currentPath'] is String
          ? json['currentPath'] as String
          : null,
      parentPath: json['parentPath'] is String
          ? json['parentPath'] as String
          : null,
      directories: _entries(json['directories']),
      files: _entries(json['files']),
    );
  }

  static List<RemoteDirectoryEntry> _entries(Object? raw) {
    final directories = <RemoteDirectoryEntry>[];
    if (raw is List) {
      for (final entry in raw) {
        if (entry is Map) {
          final name = entry['name'];
          final path = entry['path'];
          if (name is! String || path is! String || path.trim().isEmpty) {
            continue;
          }
          directories.add(
            RemoteDirectoryEntry(
              name: name.trim().isEmpty ? path : name,
              path: path,
            ),
          );
        }
      }
    }
    return directories;
  }

  Map<String, dynamic> toJson() => {
    'currentPath': currentPath,
    'parentPath': parentPath,
    'directories': [for (final entry in directories) entry.toJson()],
    if (files.isNotEmpty) 'files': [for (final entry in files) entry.toJson()],
  };
}

/// Wire shape for one entry of `GET /api/logs` — an on-disk log file the
/// host is willing to stream via `GET /api/logs/files/<name>/download`.
///
/// `modifiedAt` is null when the host sent a malformed timestamp; the
/// listing still renders.
class RemoteLogFileInfo {
  final String name;
  final int sizeBytes;
  final DateTime? modifiedAt;

  /// True for the file the daily-rolling appender is currently writing.
  final bool isCurrent;

  const RemoteLogFileInfo({
    required this.name,
    required this.sizeBytes,
    required this.modifiedAt,
    required this.isCurrent,
  });

  factory RemoteLogFileInfo.fromJson(Map<String, dynamic> json) {
    return RemoteLogFileInfo(
      name: json['name'] is String ? json['name'] as String : '',
      sizeBytes: json['sizeBytes'] is int ? json['sizeBytes'] as int : 0,
      modifiedAt: json['modifiedAt'] is String
          ? tryParseWireTime(json['modifiedAt'] as String)
          : null,
      isCurrent: json['isCurrent'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
    'name': name,
    'sizeBytes': sizeBytes,
    'modifiedAt': modifiedAt?.toWireTime(),
    'isCurrent': isCurrent,
  };
}
