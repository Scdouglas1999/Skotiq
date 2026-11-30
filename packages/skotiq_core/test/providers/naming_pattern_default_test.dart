import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart';

class _StillLoading extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() => Completer<AppSettingsState>().future;
}

class _Saved extends AppSettingsNotifier {
  _Saved(this.saved);

  final AppSettingsState saved;

  @override
  Future<AppSettingsState> build() async => saved;
}

void main() {
  test('before the settings load, frames are named the way a new install '
      'names them', () async {
    final loading = ProviderContainer(
      overrides: [appSettingsProvider.overrideWith(_StillLoading.new)],
    );
    addTearDown(loading.dispose);

    final installed = ProviderContainer(
      overrides: [
        appSettingsProvider.overrideWith(
          () => _Saved(const AppSettingsState()),
        ),
      ],
    );
    addTearDown(installed.dispose);
    await installed.read(appSettingsProvider.future);

    final pending = loading.read(namingPatternProvider);
    expect(pending.pattern, AppSettingDefs.fileNamingPattern.fallback);
    expect(pending, installed.read(namingPatternProvider));
  });
}
