import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/settings/app_settings_codec.dart';

/// The host/client settings document, key by key: its default, and what
/// [AppSettingsCodec.readDocument] reads each kind of JSON value as (the
/// value it writes back, or that it refuses it). Pinned in
/// `fixtures/settings/wire_model.json`, recorded on the hand-written model,
/// whose refusals name the error it threw. `SKOTIQ_RECORD_REPLIES=1` rewrites
/// the fixture.
final _fixture = File('test/fixtures/settings/wire_model.json');

const Map<String, Object?> _candidates = {
  'null': null,
  'true': true,
  'int': 3,
  'negative int': -2,
  'double': 3.75,
  'string': 'text',
  'empty string': '',
  'enum name': 'failOpen',
  'bool map': {'a': true},
  'double map': {'a': 1.5},
  'int map': {'a': 2},
  'location': {'latitude': 1.5, 'longitude': -2.25, 'elevation': 300.0},
  'list': [1],
};

String _encode(Object? value) => jsonEncode(value);

String _read(String key, Object? value) {
  try {
    final json = AppSettingsCodec.readDocument({key: value});
    return _encode(json[key]);
  } on SettingsDocumentError catch (error) {
    expect(error.field, key);
    return 'refused';
  }
}

/// A pinned refusal names the error the hand-written model threw.
Object? _refusalsAsRefused(Object? pinned) => pinned is Map
    ? {
        for (final MapEntry(:key, :value) in pinned.entries)
          key: value is String && value.startsWith('throws ')
              ? 'refused'
              : value,
      }
    : pinned;

Map<String, Object?> _snapshot() {
  final defaults = AppSettingsCodec.readDocument(const {});
  return {
    'order': defaults.keys.toList(),
    'keys': {
      for (final key in defaults.keys)
        key: {
          'default': _encode(defaults[key]),
          'absent': _encode(AppSettingsCodec.readDocument(const {})[key]),
          for (final MapEntry(key: label, value: value) in _candidates.entries)
            label: _read(key, value),
        },
    },
  };
}

void main() {
  test('the wire model reads and writes every key as pinned', () {
    final snapshot = _snapshot();
    if (Platform.environment['SKOTIQ_RECORD_REPLIES'] == '1') {
      _fixture.parent.createSync(recursive: true);
      _fixture.writeAsStringSync(
        '${const JsonEncoder.withIndent('  ').convert(snapshot)}\n',
      );
      return;
    }
    final pinned = jsonDecode(_fixture.readAsStringSync()) as Map;
    // The document lists the settings in table order now; JSON readers do
    // not depend on the order of an object's keys.
    expect(
      (snapshot['order']! as List).toSet(),
      (pinned['order'] as List).toSet(),
    );
    final keys = snapshot['keys']! as Map<String, Object?>;
    final pinnedKeys = pinned['keys'] as Map<String, Object?>;
    expect(keys.keys.toSet(), pinnedKeys.keys.toSet());
    for (final key in keys.keys) {
      expect(keys[key], _refusalsAsRefused(pinnedKeys[key]), reason: key);
    }
  });
}
