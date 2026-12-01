// Every settings row catalog text the Settings search offers as a row result
// must land: opening its section with that text as the target shows it and
// marks it. Each section is opened on this machine and as a linked client; a
// text passes if it lands in either.
//
// Texts that are not offered as row results (a page's own title, long
// descriptions) only need their section to open, which the catalog key
// guarantees.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/localization/skotiq_localizations.dart';
import 'package:skotiq_app/screens/settings/settings_catalog.dart';
import 'package:skotiq_app/screens/settings/settings_screen.dart';
import 'package:skotiq_app/screens/settings/widgets/settings_widgets.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart';
import 'package:skotiq_astro/skotiq_astro.dart' show CatalogManager;

import '../../harness/harness.dart';

import 'settings_row_catalog_lands_ledger.dart';

class _StubAppSettingsNotifier extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() async => const AppSettingsState();
}

String _normalized(String text) =>
    text.replaceAll(RegExp(r'\s+'), ' ').trim().toLowerCase();

/// Every Text or RichText in the open detail pane, normalized.
Iterable<(Element, String)> _paneTexts() sync* {
  final pane = find.byType(SettingsRowHighlight, skipOffstage: false);
  for (final element in find
      .descendant(
        of: pane,
        matching: find.byWidgetPredicate(
          (w) => w is Text || w is RichText,
          skipOffstage: false,
        ),
        skipOffstage: false,
      )
      .evaluate()) {
    final text = switch (element.widget) {
      Text(:final data?) => data,
      Text(:final textSpan?) => textSpan.toPlainText(),
      RichText(:final text) => text.toPlainText(),
      _ => null,
    };
    if (text != null) yield (element, _normalized(text));
  }
}

/// Does [widget] paint an opaque fill over anything behind it?
bool _opaqueFill(Widget widget) {
  final color = switch (widget) {
    ColoredBox(:final color) => color,
    DecoratedBox(decoration: BoxDecoration(:final color)) => color,
    _ => null,
  };
  return (color?.a ?? 0) >= 1;
}

/// Is [element] inside a row tinted as the search target, with no opaque
/// fill between the tint and the text hiding it?
bool _marked(Element element) {
  var marked = false;
  var hidden = false;
  element.visitAncestorElements((ancestor) {
    final widget = ancestor.widget;
    if (widget is AnimatedContainer) {
      final decoration = widget.decoration;
      marked = !hidden &&
          decoration is BoxDecoration &&
          (decoration.color?.a ?? 0) > 0;
      return false;
    }
    if (_opaqueFill(widget)) hidden = true;
    return true;
  });
  return marked;
}

const _states = ['this machine', 'linked client'];

List<Override> _stateOverrides(String state) => switch (state) {
      'linked client' => [
          isRemoteModeProvider.overrideWithValue(true),
          isRemoteClientProvider.overrideWithValue(true),
        ],
      _ => const [],
    };

/// The texts of [key]'s catalog entries that land in [state].
Future<({Set<String> targets, Set<String> landed})> _landIn(
  WidgetTester tester,
  String key,
  String state,
) async {
  final section = SettingsSectionId.values.singleWhere((s) => s.key == key);
  final target = ValueNotifier<String?>(null);
  addTearDown(target.dispose);
  final handle = await pumpAppScreen(
    tester,
    ValueListenableBuilder<String?>(
      valueListenable: target,
      builder: (context, row, _) =>
          SettingsScreen(initialSection: section, initialRow: row),
    ),
    size: const Size(1280, 900),
    settle: false,
    extraOverrides: [
      appSettingsProvider.overrideWith(_StubAppSettingsNotifier.new),
      plateSolverDetectionProvider.overrideWith(
        (ref) async => const PlateSolverDetection(
          astapPath: '/detected/astap',
          catalogPath: '/detected/catalog',
        ),
      ),
      plateSolverPreferenceProvider.overrideWith(
        (ref) async => const PlateSolverPreference(),
      ),
      ..._stateOverrides(state),
    ],
  );
  // Some pages read files or the backend before they show their rows.
  for (var attempt = 0; attempt < 10; attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
  final context = tester.element(find.byType(SettingsScreen));
  final l10n = context.l10n;
  final label = buildSettingsGroups(context)
      .expand((group) => group.sections)
      .singleWhere((s) => s.id == section)
      .label
      .toLowerCase();

  final targets = <String>{};
  for (final row in kSettingsRowCatalog[key]!) {
    for (final (text, isKey) in [
      (row.title, row.titleIsKey),
      if (row.subtitle case final subtitle?) (subtitle, row.subtitleIsKey),
    ]) {
      final shown = isKey ? l10n.text(text) : text;
      final term = shown.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (!isRowShapedSettingsTerm(term)) continue;
      if (term.toLowerCase() == label) continue;
      targets.add(term);
    }
  }

  // A text tinted with no search target is tinted by something else.
  final tintedAnyway = {
    for (final (element, text) in _paneTexts())
      if (_marked(element)) text,
  };
  final landed = <String>{};
  for (final term in targets) {
    target.value = term;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final want = _normalized(term);
    if (!tintedAnyway.contains(want) &&
        _paneTexts().any((e) => e.$2 == want && _marked(e.$1))) {
      landed.add(term);
    }
  }
  target.value = null;
  await tester.pump(const Duration(seconds: 5));
  await handle.unmount(tester);
  return (targets: targets, landed: landed);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory scratch;

  setUpAll(() async {
    scratch = await Directory.systemTemp.createTemp('skotiq_row_catalog_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => scratch.path,
    );
    await CatalogManager.instance.initialize('${scratch.path}/catalogs');
  });

  tearDownAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    if (await scratch.exists()) await scratch.delete(recursive: true);
  });

  final targets = <String, Set<String>>{};
  final landed = <String, Set<String>>{};

  for (final key in kSettingsRowCatalog.keys) {
    for (final state in _states) {
      testWidgets('open "$key" as $state and target each row result', (
        tester,
      ) async {
        final defaultOnError = FlutterError.onError;
        FlutterError.onError = (details) {
          if (details.exceptionAsString().contains('overflowed')) return;
          defaultOnError?.call(details);
        };
        addTearDown(() => FlutterError.onError = defaultOnError);

        final result = await _landIn(tester, key, state);
        (targets[key] ??= {}).addAll(result.targets);
        (landed[key] ??= {}).addAll(result.landed);
      });
    }
  }

  for (final key in kSettingsRowCatalog.keys) {
    test('every row result of "$key" opens its page and marks its row', () {
      final misses = targets[key]!.difference(landed[key]!);
      final known = kKnownCatalogMisses[key] ?? const <String>{};
      expect(
        misses.difference(known),
        isEmpty,
        reason: 'these row results of "$key" do not land',
      );
      expect(
        known.difference(misses),
        isEmpty,
        reason: 'these now land; take them out of kKnownCatalogMisses',
      );
    });
  }

  test('every catalog key is a Settings section', () {
    final keys = {for (final id in SettingsSectionId.values) id.key};
    expect(kSettingsRowCatalog.keys.toSet().difference(keys), isEmpty);
  });
}
