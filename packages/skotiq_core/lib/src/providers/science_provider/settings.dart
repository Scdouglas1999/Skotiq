part of '../science_provider.dart';

class ScienceSettingsNotifier extends AsyncNotifier<ScienceSettings> {
  @override
  Future<ScienceSettings> build() async =>
      ScienceSettings.fromRows(await _loadScienceSettingsMap(ref));

  Future<void> _writeTail = Future<void>.value();

  Future<void> _serialized(
    Future<void> Function(ScienceSettings current) operation,
  ) {
    final result = _writeTail.then((_) async {
      final current = state.valueOrNull;
      if (current == null) {
        throw StateError(
          'Science settings are not loaded; refusing to overwrite them '
          'with defaults.',
        );
      }
      await operation(current);
    });
    _writeTail = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return result;
  }

  Future<void> _update<T>(
    Setting<T> setting,
    T value,
    ScienceSettings Function(ScienceSettings current) change,
  ) {
    return _serialized((current) async {
      final updated = change(current);
      await _writeScienceSettings(ref, setting.toRows(value));
      state = AsyncData(updated);
    });
  }

  Future<void> setAdvancedModeEnabled(bool enabled) => _update(
    StoreSettings.scienceAdvancedMode,
    enabled,
    (current) => current.copyWith(advancedModeEnabled: enabled),
  );

  Future<void> setOverlayEnabled(bool enabled) => _update(
    StoreSettings.scienceOverlay,
    enabled,
    (current) => current.copyWith(overlayEnabled: enabled),
  );

  static const _featureSettings = {
    ScienceFeature.photometry: StoreSettings.sciencePhotometry,
    ScienceFeature.photometricCalibration:
        StoreSettings.sciencePhotometricCalibration,
    ScienceFeature.transparency: StoreSettings.scienceTransparency,
    ScienceFeature.psfMap: StoreSettings.sciencePsfMap,
    ScienceFeature.astrometricResiduals:
        StoreSettings.scienceAstrometricResiduals,
    ScienceFeature.movingObjects: StoreSettings.scienceMovingObjects,
    ScienceFeature.narrowbandRatios: StoreSettings.scienceNarrowbandRatios,
    ScienceFeature.frameQualityMaps: StoreSettings.scienceFrameQualityMaps,
    ScienceFeature.skyAtlas: StoreSettings.scienceSkyAtlas,
    ScienceFeature.surface3d: StoreSettings.scienceSurface3d,
  };

  Future<void> setFeatureEnabled(ScienceFeature feature, bool enabled) {
    return _update(_featureSettings[feature]!, enabled, (current) {
      return switch (feature) {
        ScienceFeature.photometry => current.copyWith(
          photometryEnabled: enabled,
        ),
        ScienceFeature.photometricCalibration => current.copyWith(
          photometricCalibrationEnabled: enabled,
        ),
        ScienceFeature.transparency => current.copyWith(
          transparencyEnabled: enabled,
        ),
        ScienceFeature.psfMap => current.copyWith(psfMapEnabled: enabled),
        ScienceFeature.astrometricResiduals => current.copyWith(
          astrometricResidualsEnabled: enabled,
        ),
        ScienceFeature.movingObjects => current.copyWith(
          movingObjectsEnabled: enabled,
        ),
        ScienceFeature.narrowbandRatios => current.copyWith(
          narrowbandRatiosEnabled: enabled,
        ),
        ScienceFeature.frameQualityMaps => current.copyWith(
          frameQualityMapsEnabled: enabled,
        ),
        ScienceFeature.surface3d => current.copyWith(surface3dEnabled: enabled),
        ScienceFeature.skyAtlas => current.copyWith(skyAtlasEnabled: enabled),
      };
    });
  }

  Future<void> setSkyAtlasLimitGb(int gb) {
    final value = StoreSettings.scienceSkyAtlasLimitGb.clean(gb);
    return _update(
      StoreSettings.scienceSkyAtlasLimitGb,
      value,
      (current) => current.copyWith(skyAtlasLimitGb: value),
    );
  }

  Future<void> setMpcObservatoryCode(String code) => _update(
    StoreSettings.scienceMpcObservatoryCode,
    code,
    (current) => current.copyWith(mpcObservatoryCode: code),
  );

  Future<void> setAavsoObserverCode(String code) => _update(
    StoreSettings.scienceAavsoObserverCode,
    code,
    (current) => current.copyWith(aavsoObserverCode: code),
  );

  Future<void> setObserverName(String name) => _update(
    StoreSettings.scienceObserverName,
    name,
    (current) => current.copyWith(observerName: name),
  );

  Future<void> setMpcAstrometricCatalog(String catalog) => _update(
    StoreSettings.scienceMpcAstrometricCatalog,
    catalog,
    (current) => current.copyWith(mpcAstrometricCatalog: catalog),
  );

  Future<void> setTnsBotId(int id) => _update(
    StoreSettings.scienceTnsBotId,
    id,
    (current) => current.copyWith(tnsBotId: id),
  );

  Future<void> setTnsBotName(String name) => _update(
    StoreSettings.scienceTnsBotName,
    name,
    (current) => current.copyWith(tnsBotName: name),
  );

  Future<void> setTnsReportingGroupId(int id) => _update(
    StoreSettings.scienceTnsReportingGroupId,
    id,
    (current) => current.copyWith(tnsReportingGroupId: id),
  );

  Future<void> setTnsDataSourceId(int id) => _update(
    StoreSettings.scienceTnsDataSourceId,
    id,
    (current) => current.copyWith(tnsDataSourceId: id),
  );

  Future<void> setTnsReporterName(String name) => _update(
    StoreSettings.scienceTnsReporterName,
    name,
    (current) => current.copyWith(tnsReporterName: name),
  );

  Future<void> setTnsUseSandbox(bool enabled) => _update(
    StoreSettings.scienceTnsUseSandbox,
    enabled,
    (current) => current.copyWith(tnsUseSandbox: enabled),
  );

  Future<void> setFitsHeaderWritebackEnabled(bool enabled) => _update(
    StoreSettings.scienceFitsHeaderWriteback,
    enabled,
    (current) => current.copyWith(fitsHeaderWritebackEnabled: enabled),
  );

  Future<void> setScienceGuideCollapsed(bool collapsed) => _update(
    StoreSettings.scienceGuideCollapsed,
    collapsed,
    (current) => current.copyWith(scienceGuideCollapsed: collapsed),
  );

  Future<void> setFrameGradeRules(FrameGradeRules rules) {
    final json = rules.isEmpty ? null : rules.toJsonString();
    return _update(
      StoreSettings.scienceFrameGradeRules,
      json,
      (current) => json == null
          ? current.copyWith(clearFrameGradeRulesJson: true)
          : current.copyWith(frameGradeRulesJson: json),
    );
  }
}

final scienceSettingsProvider =
    AsyncNotifierProvider<ScienceSettingsNotifier, ScienceSettings>(
      ScienceSettingsNotifier.new,
    );
