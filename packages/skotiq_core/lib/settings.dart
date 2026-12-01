/// The settings table of skotiq_core: every setting, its kind and its stored form.
///
/// Exports only files under `src/settings/`.
library;

export 'src/settings/app_settings_codec.dart' show SettingsDocumentError;
export 'src/settings/app_settings_state.g.dart';
export 'src/settings/app_settings_table.dart' show kAppSettingsTable;
export 'src/settings/capture_format.dart';
export 'src/settings/device_retries.dart';
export 'src/settings/dither_cadence.dart';
export 'src/settings/focuser_step_limit.dart';
export 'src/settings/guide_settle.dart';
export 'src/settings/port_range.dart';
export 'src/settings/preflight_strictness.dart';
export 'src/settings/retired_settings.dart';
export 'src/settings/settings_keys_script.dart';
export 'src/settings/setting.dart'
    show
        AdminOnly,
        DoubleSetting,
        IntSetting,
        Setting,
        SettingFamily,
        SettingSync,
        SettingValue;
export 'src/settings/settings_rows.dart';
export 'src/settings/text_scale.dart';
export 'src/settings/store_settings.dart'
    show StoreSettings, defaultSkyAtlasLimitGb;
