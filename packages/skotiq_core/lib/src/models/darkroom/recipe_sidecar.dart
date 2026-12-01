/// The `.skrecipe` sidecar a Darkroom export writes beside its file, read back.
///
/// The Rust export writes it (`processing/src/darkroom/export.rs`, `Sidecar`);
/// `test_fixtures/darkroom_sidecar/` holds a sample of what it writes, and the
/// decoder test reads that sample. Exported files outlive the build that wrote
/// them, so this reader keeps accepting every sidecar already on disk.
library;

import 'dart:convert';

/// A stored recipe, or a registry reply, could not be read as this build's
/// recipe format.
class DarkroomRecipeFormatException implements Exception {
  /// What is wrong with the document, in the vocabulary of the file — the
  /// sentence an operator is shown.
  final String message;

  /// What the reader underneath said, when a reader was what refused.
  ///
  /// Carried apart from [message] because a parser fragment ("Unexpected
  /// character") names nothing the operator chose and nothing they can do: it
  /// may FOLLOW the sentence, attributed to the reader that produced it, and it
  /// may never be the sentence. A refusal this build composes itself carries
  /// none.
  final String? detail;

  const DarkroomRecipeFormatException(this.message, {this.detail});

  @override
  String toString() =>
      'The stored recipe cannot be read: $message'
      '${detail == null ? '' : ' ($detail)'}';
}

/// Name a decoded JSON value the way JSON names it.
///
/// Refusals tell the operator what a document holds instead of what was
/// expected, and `jsonDecode` answers with Dart's own private implementation
/// classes — `_Map<String, dynamic>`, `_GrowableList` — whose spelling means
/// nothing to anyone reading the screen. This says "a JSON object" instead,
/// which is the same fact in the vocabulary of the file being read.
String darkroomJsonKind(Object? value) {
  if (value == null) return 'null';
  if (value is Map) return 'a JSON object';
  if (value is List) return 'a JSON array';
  if (value is String) return 'a JSON string';
  if (value is num) return 'a JSON number';
  if (value is bool) return 'a JSON boolean';
  return 'not a value JSON can carry';
}

/// Read a JSON number as an int, or null when the value is not an integral
/// number.
int? darkroomInteger(Object? value) {
  if (value is int) return value;
  if (value is double && value.isFinite && value == value.roundToDouble()) {
    return value.toInt();
  }
  return null;
}

/// Read a JSON number as a double, or null when the value is not a finite
/// number. Absence is reported as absence — never as zero.
double? darkroomNumber(Object? value) {
  if (value is int) return value.toDouble();
  if (value is double) return value.isFinite ? value : null;
  return null;
}

/// A `.skrecipe` sidecar's contents: the recipe's step list as stored, plus
/// the provenance the sidecar carries about the pixels it was written over.
class DarkroomSidecar {
  /// Each step's JSON, in application order.
  final List<Object?> steps;

  /// The master the sidecar's export was rendered from, when it named one.
  final String? masterPath;

  /// The recipe fingerprint the exporting build computed, when it recorded one.
  final String? fingerprint;

  /// The recipe schema version the sidecar declares, when it declares one.
  final int? schemaVersion;

  const DarkroomSidecar({
    required this.steps,
    required this.masterPath,
    required this.fingerprint,
    required this.schemaVersion,
  });
}

/// Decode a `.skrecipe` sidecar document.
///
/// Throws [DarkroomRecipeFormatException] naming what the file holds instead:
/// an import that silently produced an empty stack would look like a recipe
/// that was read and decided on nothing, and a truncated sidecar is exactly the
/// case this refusal exists for.
DarkroomSidecar decodeDarkroomSidecar(String text) {
  final Object? document;
  try {
    document = jsonDecode(text);
  } on FormatException catch (error) {
    // The reader's own words go in `detail`, never into the sentence: what the
    // operator is shown has to be about the file they chose.
    final offset = error.offset;
    throw DarkroomRecipeFormatException(
      'this file is not JSON, so it carries no recipe to read',
      detail: offset == null
          ? 'The JSON reader stopped: ${error.message}.'
          : 'The JSON reader stopped at character $offset: ${error.message}.',
    );
  }
  if (document is! Map<String, dynamic>) {
    throw DarkroomRecipeFormatException(
      'this file holds ${darkroomJsonKind(document)}, and a .skrecipe sidecar '
      'is a JSON object',
    );
  }
  final kind = document['kind'];
  // 'nsrecipe' is the discriminator sidecars written before the rebrand
  // declare; the document shape is identical.
  if (kind != 'skrecipe' && kind != 'nsrecipe') {
    throw DarkroomRecipeFormatException(
      kind is String
          ? 'this file declares itself a "$kind" document, not the "skrecipe" '
                'sidecar an export writes'
          : 'this file declares no "kind", so it is not a .skrecipe sidecar '
                'this build can read',
    );
  }
  final recipe = document['recipe'];
  if (recipe is! Map<String, dynamic>) {
    throw const DarkroomRecipeFormatException(
      'this sidecar carries no recipe object, so it names no operations',
    );
  }
  final steps = recipe['steps'];
  if (steps is! List) {
    throw DarkroomRecipeFormatException(
      'this sidecar\'s recipe carries ${darkroomJsonKind(steps)} where its '
      'step list belongs',
    );
  }
  final masterPath = document['masterPath'] ?? recipe['baseMasterRef'];
  final fingerprint = document['fingerprint'];
  return DarkroomSidecar(
    steps: List.unmodifiable(steps),
    masterPath: masterPath is String && masterPath.isNotEmpty
        ? masterPath
        : null,
    fingerprint: fingerprint is String && fingerprint.isNotEmpty
        ? fingerprint
        : null,
    schemaVersion: darkroomInteger(document['schemaVersion']),
  );
}
