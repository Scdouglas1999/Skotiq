/// The stored-row and host/client wire forms of [AppSettingsState], derived
/// from the settings table. The wire form is the settings document: one JSON
/// object with each setting a linked client changes on the host by wire
/// name, the site as `location`, and the fields no setting stands behind.
library;

import '../models/settings/app_settings_values.dart' show SafetyFailMode;
import 'app_settings_state.g.dart';
import 'app_settings_table.dart';
import 'setting.dart';

abstract final class AppSettingsCodec {
  static final Map<String, Setting<Object?>> _byKey = {
    for (final setting in kAppSettingsTable)
      for (final key in setting.keys) key: setting,
  };

  static final Map<String, Setting<Object?>> _byWire = {
    for (final setting in kAppSettingsTable)
      if (setting.sync == SettingSync.host) setting.wire: setting,
  };

  /// The settings [AppSettingsState] holds: all but those
  /// [Setting.heldNatively].
  static final List<Setting<Object?>> _held = [
    for (final setting in kAppSettingsTable)
      if (!setting.heldNatively) setting,
  ];

  /// Every `app_settings` row a setting is declared under.
  static final Set<String> storedKeys = Set.unmodifiable(_byKey.keys);

  /// Rows of the settings [Setting.heldNatively]: never read or written.
  static final Set<String> heldNativelyKeys = Set.unmodifiable({
    for (final setting in kAppSettingsTable)
      if (setting.heldNatively) ...setting.keys,
  });

  /// Rows a linked client can change on the host through the typed settings.
  static final Set<String> hostKeys = Set.unmodifiable({
    for (final setting in kAppSettingsTable)
      if (setting.sync == SettingSync.host) setting.key,
  });

  /// Rows a linked client reads and writes through the host's key/value
  /// store.
  static final Set<String> hostStoreKeys = Set.unmodifiable({
    for (final setting in kAppSettingsTable)
      if (setting.sync == SettingSync.hostStore) setting.key,
  });

  /// Display rows a linked client keeps in its own database.
  static final Set<String> clientOwnKeys = Set.unmodifiable({
    for (final setting in kAppSettingsTable)
      if (setting.clientKeepsOwn) setting.key,
  });

  /// Rows that never leave the computer whose database holds them.
  static final Set<String> thisComputerKeys = Set.unmodifiable({
    for (final setting in kAppSettingsTable)
      if (setting.sync == SettingSync.thisComputer || setting.clientKeepsOwn)
        setting.key,
  });

  /// Wire fields of the typed settings that a linked client changes only
  /// with admin access to the host, and why ([Setting.adminOnly]).
  static final Map<String, AdminOnly> adminOnlyWireFields = Map.unmodifiable({
    for (final setting in _byWire.values)
      if (setting.adminOnly != null) setting.wire: setting.adminOnly!,
  });

  /// Every wire field a setting stands behind.
  static final Set<String> wireFields = Set.unmodifiable(_byWire.keys);

  /// Wire fields of the settings [Setting.heldNatively].
  static final Set<String> heldNativelyWireFields = Set.unmodifiable({
    for (final setting in _byWire.values)
      if (setting.heldNatively) setting.wire,
  });

  /// The setting stored under [key], if any.
  static Setting<Object?>? settingForKey(String key) => _byKey[key];

  /// The settings held in a full set of stored [rows]. A missing or
  /// unreadable row reads as the setting's default.
  static AppSettingsState fromRows(Map<String, String> rows) =>
      AppSettingsState.fromValues(
        (setting) => setting.fromRows(rows, setting.fallback),
      );

  /// Every stored row for [state].
  static Map<String, String> toRows(AppSettingsState state) => {
    for (final setting in _held) ...setting.toRows(state.valueOf(setting)),
  };

  /// [current] with the settings named in [rows] replaced. An unreadable row
  /// keeps the current value.
  static AppSettingsState applyRows(
    AppSettingsState current,
    Map<String, String> rows,
  ) {
    var next = current;
    final seen = <Setting<Object?>>{};
    for (final key in rows.keys) {
      final setting = _byKey[key];
      if (setting == null || setting.heldNatively || !seen.add(setting)) {
        continue;
      }
      next = next.withValue(
        setting,
        setting.fromRows(rows, current.valueOf(setting)),
      );
    }
    return next;
  }

  /// The settings document for [state], every field in document order. The
  /// settings [Setting.heldNatively] take their values from [heldNatively]
  /// (by wire name), else their defaults.
  static Map<String, Object?> toWire(
    AppSettingsState state, {
    Map<String, Object?> heldNatively = const {},
  }) {
    final json = <String, Object?>{
      'location': <String, Object?>{
        'latitude': state.latitude,
        'longitude': state.longitude,
        'elevation': state.elevation,
      },
    };
    for (final setting in _byWire.values) {
      json[setting.wire] = setting.heldNatively
          ? heldNatively[setting.wire]
          : setting.toJson(state.valueOf(setting));
    }
    json.addAll(_documentOnlyFields);
    return readDocument(json);
  }

  /// The settings [document] stands for. Settings it does not carry are at
  /// their defaults.
  ///
  /// Throws [SettingsDocumentError] for a field of the wrong shape.
  static AppSettingsState fromWire(Map<String, Object?> document) {
    final json = readDocument(document);
    var state = const AppSettingsState();
    for (final setting in _byWire.values) {
      if (setting.heldNatively) continue;
      final value = setting.fromJson(json[setting.wire]);
      if (!identical(value, invalidWireValue)) {
        state = state.withValue(setting, value);
      }
    }
    final location = json['location'];
    if (location is Map<String, Object?>) {
      state = state.copyWith(
        latitude: location['latitude']! as double,
        longitude: location['longitude']! as double,
        elevation: location['elevation']! as double,
      );
    }
    return state;
  }

  /// [json] as a full settings document: every field, in document order, an
  /// absent or null one at its wire default and numbers as their field's
  /// type. Keys that are not fields are dropped.
  ///
  /// Throws [SettingsDocumentError] for a field of the wrong shape.
  static Map<String, Object?> readDocument(Map<String, Object?> json) => {
    'location': _readLocation(json['location']),
    for (final setting in _byWire.values)
      setting.wire: _readField(setting, json[setting.wire]),
    for (final MapEntry(:key, :value) in _documentOnlyFields.entries)
      key: _readDocumentOnly(key, value, json[key]),
  };

  /// Every field of the settings document, in document order.
  static final List<String> documentFields = List.unmodifiable(
    readDocument(const {}).keys,
  );

  /// Fields of the settings document no setting stands behind, at the values
  /// the host serves.
  static const Map<String, Object?> _documentOnlyFields = {
    'useSimulationMode': false,
    'observer': '',
    'telescope': '',
    'instrument': '',
    'updateCheckEnabled': true,
    'updateServerUrl': '',
    'updateChannel': 'stable',
    'updateCheckIntervalHours': 24,
    'skippedUpdateVersion': '',
    'mountSiteSyncMode': 'ask',
  };

  /// Enums the document carries as one of their names; every other enum
  /// field takes any text.
  static const Set<Type> _namedEnums = {SafetyFailMode};

  static Object? _wireDefault(Setting<Object?> setting) {
    if (setting.isNullable) return null;
    if (setting is TextSetting && setting.emptyWireIsFallback) return '';
    return setting.toJson(setting.fallback);
  }

  static Object? _readField(Setting<Object?> setting, Object? value) {
    if (value == null) return _wireDefault(setting);
    Never refuse(String expected) => throw SettingsDocumentError(
      setting.wire,
      'settings.${setting.wire} must be $expected',
    );
    switch (setting) {
      case BoolSetting() || OptionalBoolSetting():
        return value is bool ? value : refuse('true or false');
      case IntSetting() || OptionalIntSetting():
        return value is num ? value.toInt() : refuse('a number');
      case DoubleSetting() || OptionalDoubleSetting():
        return value is num ? value.toDouble() : refuse('a number');
      case EnumSetting(:final values)
          when _namedEnums.contains(setting.fallback.runtimeType):
        if (value is String && values.any((v) => v.name == value)) {
          return value;
        }
        return refuse('one of ${values.map((v) => v.name).join(', ')}');
      case TextSetting() || OptionalTextSetting() || EnumSetting():
        return value is String ? value : refuse('text');
      case BoolMapSetting():
        if (value is! Map<String, Object?>) refuse('an object of switches');
        return {
          for (final MapEntry(:key, value: entry) in value.entries)
            key: entry is bool ? entry : refuse('an object of switches'),
        };
      case DoubleMapSetting():
        if (value is! Map<String, Object?>) refuse('an object of numbers');
        return {
          for (final MapEntry(:key, value: entry) in value.entries)
            key: entry is num
                ? entry.toDouble()
                : refuse('an object of numbers'),
        };
    }
  }

  static Map<String, Object?>? _readLocation(Object? value) {
    if (value == null) return null;
    const expected = 'an object with latitude, longitude and elevation';
    if (value is! Map<String, Object?>) {
      throw const SettingsDocumentError(
        'location',
        'settings.location must be $expected',
      );
    }
    double coordinate(String key) => switch (value[key]) {
      final num n => n.toDouble(),
      _ => throw const SettingsDocumentError(
        'location',
        'settings.location must be $expected',
      ),
    };
    return {
      'latitude': coordinate('latitude'),
      'longitude': coordinate('longitude'),
      'elevation': coordinate('elevation'),
    };
  }

  static Object? _readDocumentOnly(
    String key,
    Object? fallback,
    Object? value,
  ) {
    if (value == null) return fallback;
    final ok = switch (fallback) {
      bool() => value is bool,
      int() => value is num,
      _ => value is String,
    };
    if (!ok) {
      throw SettingsDocumentError(key, 'settings.$key has the wrong shape');
    }
    return fallback is int ? (value as num).toInt() : value;
  }

  /// [current] with the one wire field [wireKey] set to [value], or null
  /// when the field is not a setting [AppSettingsState] holds or the value
  /// has the wrong shape.
  static AppSettingsState? applyWireChange(
    AppSettingsState current,
    String wireKey,
    Object? value,
  ) {
    final setting = _byWire[wireKey];
    if (setting == null || setting.heldNatively) return null;
    final decoded = setting.fromJson(value);
    if (identical(decoded, invalidWireValue)) return null;
    return current.withValue(setting, decoded);
  }
}

/// A settings document field of the wrong shape.
final class SettingsDocumentError extends FormatException {
  const SettingsDocumentError(this.field, String message) : super(message);

  /// The document field, by wire name.
  final String field;
}
