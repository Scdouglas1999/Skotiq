// Every settings row catalog text the Settings search offers as a row result
// must land: opening its section with that text as the target shows it and
// marks it, or marks the row that stands in for it while it is not on the page
// (the row that shows it once changed, opens the dialog it is in, or says where
// it lives instead). Each section is opened on this machine, as a linked client
// with no access to the host's settings, with host access but no admin rights,
// and with admin access, and in the states its
// own rows need; a text must land wherever the search offers it: on this
// machine, on each kind of linked client, and on a phone for the sections
// opened there.
//
// Texts that are not offered as row results (a page's own title, long
// descriptions, a page's loading and failure states) only need their section
// to open, which the catalog key guarantees.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/localization/skotiq_localizations.dart';
import 'package:skotiq_app/screens/settings/settings_catalog.dart';
import 'package:skotiq_app/screens/settings/settings_screen.dart';
import 'package:skotiq_app/screens/equipment/profile_actions.dart'
    show selectedEquipmentProfileIdProvider;
import 'package:skotiq_app/screens/settings/widgets/settings_widgets.dart';
import 'package:skotiq_core/backend.dart'
    show HostCloudSync, HostPlugins, HostRigSettings, HostSettingsRows;
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart';
import 'package:skotiq_core/utils.dart' show DeviceTraits;
import 'package:skotiq_remote_protocol/wire_models.dart'
    show RemotePluginManifest;
import 'package:skotiq_astro/skotiq_astro.dart' show CatalogManager;
import 'package:skotiq_app/screens/settings/settings_search_terms.dart';

import '../../harness/harness.dart';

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

class _Matrix extends RoutingMatrixNotifier {
  @override
  Future<NotificationRoutingMatrix> build() async =>
      NotificationRoutingMatrix.defaults();
}

class _Email extends EmailConfigNotifier {
  @override
  Future<EmailTransportConfig> build() async => const EmailTransportConfig();
}

class _Webhook extends WebhookConfigNotifier {
  @override
  Future<WebhookTransportConfig> build() async =>
      const WebhookTransportConfig();
}

class _Pushover extends PushoverConfigNotifier {
  @override
  Future<PushoverTransportConfig> build() async =>
      const PushoverTransportConfig();
}

class _Telegram extends TelegramConfigNotifier {
  @override
  Future<TelegramTransportConfig> build() async =>
      const TelegramTransportConfig();
}

class _Discord extends DiscordConfigNotifier {
  @override
  Future<DiscordTransportConfig> build() async =>
      const DiscordTransportConfig();
}

class _Mqtt extends MqttConfigNotifier {
  @override
  Future<MqttTransportConfig> build() async => const MqttTransportConfig();
}

/// The state a section's rows need beyond the defaults: the saved settings
/// each page reads before it shows its forms.
List<Override> _sectionOverrides(String key) => switch (key) {
      'notifications' => [
          notificationRoutingMatrixProvider.overrideWith(_Matrix.new),
          emailTransportConfigProvider.overrideWith(_Email.new),
          webhookTransportConfigProvider.overrideWith(_Webhook.new),
          pushoverTransportConfigProvider.overrideWith(_Pushover.new),
          telegramTransportConfigProvider.overrideWith(_Telegram.new),
          discordTransportConfigProvider.overrideWith(_Discord.new),
          mqttTransportConfigProvider.overrideWith(_Mqtt.new),
        ],
      _ => const [],
    };

/// Does a row that stands in for [term] (a row not on the page now) show as
/// the search target?
bool _standInMarked(String term, SkotiqLocalizations l10n) {
  bool answers(List<SettingsRowEntry> rows) => rows.any((row) {
        String shown(String text, bool isKey) =>
            _normalized(isKey ? l10n.text(text) : text);
        return shown(row.title, row.titleIsKey) == term ||
            (row.subtitle != null &&
                shown(row.subtitle!, row.subtitleIsKey) == term);
      });
  final pane = find.byType(SettingsRowHighlight, skipOffstage: false);
  final standIns = find.descendant(
    of: pane,
    matching: find.byWidgetPredicate(
      (w) => switch (w) {
        SettingRow(:final standsInFor) ||
        SettingsSearchTarget(:final standsInFor) ||
        SettingsSection(:final standsInFor) =>
          answers(standsInFor),
        _ => false,
      },
      skipOffstage: false,
    ),
    skipOffstage: false,
  );
  for (final standIn in standIns.evaluate()) {
    // The stand-in's own tint is the first one under it.
    final tint = find
        .descendant(
          of: find.byElementPredicate((e) => e == standIn, skipOffstage: false),
          matching: find.byType(AnimatedContainer, skipOffstage: false),
          skipOffstage: false,
        )
        .evaluate()
        .firstOrNull
        ?.widget as AnimatedContainer?;
    final decoration = tint?.decoration;
    if (decoration is BoxDecoration && (decoration.color?.a ?? 0) > 0) {
      return true;
    }
  }
  return false;
}

class _ConnectedWheel extends FilterWheelStateNotifier {
  _ConnectedWheel(super.ref) {
    state = const FilterWheelState(
      connectionState: DeviceConnectionState.connected,
      filterNames: ['L', 'R', 'G', 'B'],
    );
  }
}

const _thisMachine = 'this machine';
const _linkedClient = 'linked client';
const _linkedAdmin = 'linked client with admin access';
const _linkedControl = 'linked client with host access but no admin rights';
const _phone = 'phone';

/// The imaging computer's settings as an admin link reads them: what a fresh
/// install has.
class _AdminHostSettings extends Mock implements HostRigSettings {
  @override
  Future<HostSettingsRows> getSettingsStore() async =>
      const HostSettingsRows({}, adminAccess: true);

  @override
  Future<void> updateSettingsStore(
    Map<String, String> settings, {
    List<String> remove = const [],
  }) async {}

  @override
  Future<HomeAssistantHostSettings> getHomeAssistantHostSettings() async =>
      const HomeAssistantHostSettings(
        config: HomeAssistantDiscoveryConfig(),
        broker: MqttTransportConfig(),
        brokerPasswordConfigured: false,
      );

  @override
  Future<AppSettingsState> getSettings() async => const AppSettingsState();

  @override
  Future<MeridianFlipSettings> getMeridianFlipSettings() async =>
      const MeridianFlipSettings();

  @override
  Future<Map<String, String>> getScienceSettings() async => const {};

  @override
  Future<Map<String, String>> getSmartNightSettings() async => const {};
}

/// The imaging computer's settings as a control link reads them: the host
/// answers, but its settings store refuses edits from this link.
class _ControlHostSettings extends _AdminHostSettings {
  @override
  Future<HostSettingsRows> getSettingsStore() async =>
      const HostSettingsRows({}, adminAccess: false);
}

/// The imaging computer's cloud backup, not set up.
class _HostCloudSync extends Mock implements HostCloudSync {
  @override
  Future<SyncStatus> getCloudSyncStatus() async => const SyncStatus(
        configured: false,
        autoPushEnabled: false,
        machineName: 'rig',
        serverUrl: '',
        pushInProgress: false,
      );
}

/// The imaging computer's built-in plugins.
class _HostPlugins extends Mock implements HostPlugins {
  @override
  Future<List<RemotePluginManifest>> listPlugins() async => [
        for (final (id, name) in const [
          ('discord', 'Discord webhook'),
          ('pushover', 'Pushover'),
          ('home_assistant', 'Home Assistant'),
        ])
          RemotePluginManifest(
            id: id,
            name: name,
            version: '1.0.0',
            enabled: false,
            signed: false,
            signatureValid: false,
            source: 'bundled',
            runtimeLoaded: true,
            canEnable: true,
          ),
      ];
}

/// A state a section is opened in. [modes] are the places a search is made
/// from ([_thisMachine], [_linkedClient], [_linkedAdmin], [_linkedControl],
/// [_phone]) whose row
/// results it may land.
typedef _State = ({
  String name,
  List<Override> overrides,
  DeviceTraits? device,
  Set<String> modes,
});

/// The states each section is opened in: this machine and a linked client for
/// every section, plus the states of this machine that show a section's other
/// rows (a filter wheel, a profile to edit, no plate solver) and a phone, whose
/// search offers the demo rig rows.
List<_State> _statesFor(String key) => [
      (
        name: _thisMachine,
        overrides: const [],
        device: null,
        modes: const {_thisMachine},
      ),
      (
        name: _linkedClient,
        overrides: [
          isRemoteModeProvider.overrideWithValue(true),
          isRemoteClientProvider.overrideWithValue(true),
        ],
        device: null,
        modes: const {_linkedClient},
      ),
      (
        name: _linkedAdmin,
        overrides: [
          isRemoteModeProvider.overrideWithValue(true),
          isRemoteClientProvider.overrideWithValue(true),
          linkedHostRigSettingsProvider.overrideWithValue(
            _AdminHostSettings(),
          ),
          linkedHostEventsProvider.overrideWithValue(
            () => const Stream<SkotiqEvent>.empty(),
          ),
          linkedHostPluginsProvider.overrideWithValue(_HostPlugins()),
          linkedHostCloudSyncProvider.overrideWithValue(_HostCloudSync()),
        ],
        device: null,
        modes: const {_linkedAdmin},
      ),
      (
        name: _linkedControl,
        overrides: [
          isRemoteModeProvider.overrideWithValue(true),
          isRemoteClientProvider.overrideWithValue(true),
          linkedHostRigSettingsProvider.overrideWithValue(
            _ControlHostSettings(),
          ),
          linkedHostEventsProvider.overrideWithValue(
            () => const Stream<SkotiqEvent>.empty(),
          ),
          linkedHostPluginsProvider.overrideWithValue(_HostPlugins()),
          linkedHostCloudSyncProvider.overrideWithValue(_HostCloudSync()),
        ],
        device: null,
        modes: const {_linkedControl},
      ),
      ...switch (key) {
        'autofocus' => [
            (
              name: 'with a filter wheel',
              overrides: [
                filterWheelStateProvider.overrideWith(_ConnectedWheel.new),
              ],
              device: null,
              modes: const {_thisMachine},
            ),
          ],
        'plate-solving' => [
            (
              name: 'with no plate solver',
              overrides: [
                plateSolverDetectionProvider.overrideWith(
                  (ref) async => const PlateSolverDetection(),
                ),
              ],
              device: null,
              modes: const {_thisMachine},
            ),
          ],
        'equipment-profiles' => [
            (
              name: 'with a profile',
              overrides: [
                equipmentProfileListProvider.overrideWithValue(const [
                  EquipmentProfileModel(id: 1, name: 'Refractor'),
                ]),
                selectedEquipmentProfileIdProvider.overrideWith((ref) => 1),
              ],
              device: null,
              modes: const {_thisMachine},
            ),
          ],
        'replay-debug' => [
            (
              name: 'on a phone',
              overrides: const [],
              device: DeviceTraits.phone,
              modes: const {_phone},
            ),
          ],
        _ => const <_State>[],
      },
    ];

/// The texts of [key]'s catalog entries that land with [stateOverrides], and
/// whether the page saw admin access to the host's settings.
Future<({Set<String> targets, Set<String> landed, bool? adminAccess})> _landIn(
  WidgetTester tester,
  String key,
  List<Override> stateOverrides,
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
      ..._sectionOverrides(key),
      ...stateOverrides,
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
  final adminAccess = await tester.runAsync(
    () => ProviderScope.containerOf(context).read(
      hostAdminAccessProvider.future,
    ),
  );
  final l10n = context.l10n;
  final label = buildSettingsGroups(context)
      .expand((group) => group.sections)
      .singleWhere((s) => s.id == section)
      .label
      .toLowerCase();

  final offered = {
    for (final term in settingsSearchTerms(key)) term.toLowerCase(),
  };
  final targets = <String>{};
  for (final row in kSettingsRowCatalog[key]!) {
    if (!row.searchable) continue;
    for (final (text, isKey) in [
      (row.title, row.titleIsKey),
      if (row.subtitle case final subtitle?) (subtitle, row.subtitleIsKey),
    ]) {
      final shown = isKey ? l10n.text(text) : text;
      final term = shown.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (!isRowShapedSettingsTerm(term)) continue;
      if (term.toLowerCase() == label) continue;
      if (!offered.contains(term.toLowerCase())) continue;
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
        (_paneTexts().any((e) => e.$2 == want && _marked(e.$1)) ||
            _standInMarked(want, l10n))) {
      landed.add(term);
    }
  }
  target.value = null;
  await tester.pump(const Duration(seconds: 5));
  await handle.unmount(tester);
  return (targets: targets, landed: landed, adminAccess: adminAccess);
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

  // Section key, then mode, then the row results the search offers there and
  // the texts that landed.
  final targets = <String, Map<String, Set<String>>>{};
  final landed = <String, Map<String, Set<String>>>{};

  for (final key in kSettingsRowCatalog.keys) {
    for (final state in _statesFor(key)) {
      testWidgets('open "$key" as ${state.name} and target each row result', (
        tester,
      ) async {
        final defaultOnError = FlutterError.onError;
        FlutterError.onError = (details) {
          if (details.exceptionAsString().contains('overflowed')) return;
          defaultOnError?.call(details);
        };
        addTearDown(() => FlutterError.onError = defaultOnError);

        if (state.device case final device?) {
          DeviceTraits.debugOverride = device;
          addTearDown(() => DeviceTraits.debugOverride = null);
        }
        final result = await _landIn(tester, key, state.overrides);
        if (state.modes.contains(_linkedAdmin)) {
          expect(result.adminAccess, isTrue,
              reason: 'the page reads the host store with admin access');
        }
        if (state.modes.contains(_linkedControl)) {
          expect(result.adminAccess, isFalse,
              reason: 'the page reads the host store without admin access');
        }
        for (final mode in state.modes) {
          ((targets[key] ??= {})[mode] ??= {}).addAll(result.targets);
          ((landed[key] ??= {})[mode] ??= {}).addAll(result.landed);
        }
      });
    }
  }

  for (final key in kSettingsRowCatalog.keys) {
    for (final mode in {
      _thisMachine,
      _linkedClient,
      for (final state in _statesFor(key)) ...state.modes,
    }) {
      test(
          'every row result of "$key" opens its page and marks its row, '
          'searched on $mode', () {
        expect(
          targets[key]![mode]!.difference(landed[key]![mode] ?? const {}),
          isEmpty,
          reason: 'these row results of "$key" do not land on $mode',
        );
      });
    }
  }

  test('every catalog key is a Settings section', () {
    final keys = {for (final id in SettingsSectionId.values) id.key};
    expect(kSettingsRowCatalog.keys.toSet().difference(keys), isEmpty);
  });
}
