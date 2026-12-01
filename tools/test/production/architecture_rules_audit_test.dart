import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../support/tool_harness.dart';

/// Self-test for tools/production/architecture_rules_audit.dart.
///
/// Builds a small workspace in a temp dir (layered pubspecs, a node table,
/// Rust crates, a baseline) that passes, then breaks one rule per case and
/// asserts the audit fails with the rule's id and its "where it goes instead"
/// text, and that the allowed places and the baseline still pass.
void main() {
  _case('clean workspace passes', (_) async {}, exitCode: 0);

  _case(
    'skotiq_ui importing skotiq_core fails',
    (root) => _write(
      root,
      'packages/skotiq_ui/lib/src/badge.dart',
      "import 'package:skotiq_core/models.dart';\n",
    ),
    exitCode: 1,
    stderrHas: [
      '[package-direction]',
      'skotiq_ui uses skotiq_core',
      'Where it goes instead: skotiq_ui is the design system',
    ],
  );

  _case(
    'skotiq_app importing skotiq_bridge without an exception fails',
    (root) => _bridgeImport(root, marker: null),
    exitCode: 1,
    stderrHas: [
      '[package-direction]',
      'skotiq_app imports skotiq_bridge without a reviewed exception',
      'bridge_boundary_whitelist.json',
    ],
  );

  _case(
    'skotiq_app importing skotiq_bridge under an unknown exception fails',
    (root) => _bridgeImport(root, marker: 'not_listed'),
    exitCode: 1,
    stderrHas: ['under the unknown exception "not_listed"'],
  );

  _case(
    'skotiq_app importing skotiq_bridge under a listed exception passes',
    (root) => _bridgeImport(root, marker: 'status_types'),
    exitCode: 0,
  );

  _case('a skotiq_app test importing skotiq_bridge passes', (root) async {
    await _bridgeImport(root, marker: null);
    await Directory(
      '${root.path}/packages/skotiq_app/test',
    ).create(recursive: true);
    await File(
      '${root.path}/packages/skotiq_app/lib/screens/status.dart',
    ).rename('${root.path}/packages/skotiq_app/test/status_test.dart');
  }, exitCode: 0);

  _case(
    'skotiq_core declaring skotiq_app in its pubspec fails',
    (root) => _write(
      root,
      'packages/skotiq_core/pubspec.yaml',
      _pubspec('skotiq_core', ['skotiq_astro', 'skotiq_app']),
    ),
    exitCode: 1,
    stderrHas: [
      'packages/skotiq_core/pubspec.yaml:',
      'skotiq_core uses skotiq_app',
    ],
  );

  _case(
    'skotiq_astro importing Flutter fails',
    (root) => _write(
      root,
      'packages/skotiq_astro/lib/src/sky.dart',
      "import 'package:flutter/foundation.dart';\n",
    ),
    exitCode: 1,
    stderrHas: ['skotiq_astro is pure Dart and may not import Flutter'],
  );

  _case(
    'a package with no layering row fails',
    (root) => _write(
      root,
      'packages/skotiq_extra/pubspec.yaml',
      _pubspec('skotiq_extra', []),
    ),
    exitCode: 1,
    stderrHas: ['package skotiq_extra has no row in the layering table'],
  );

  _case(
    'a driver crate depending on the sequencer fails',
    (root) => _write(
      root,
      'native/skotiq_native/device/Cargo.toml',
      _cargo('skotiq_device', ['skotiq_sequencer']),
    ),
    exitCode: 1,
    stderrHas: [
      'skotiq_device depends on skotiq_sequencer',
      'Driver crates speak the skotiq_device vocabulary',
    ],
  );

  _case(
    'any crate may take the fixtures crate as a dev-dependency',
    (root) => _write(
      root,
      'native/skotiq_native/device/Cargo.toml',
      _cargo('skotiq_device', [], devDeps: ['skotiq_wire_fixtures']),
    ),
    exitCode: 0,
  );

  _case(
    'the fixtures crate as a shipped dependency fails',
    (root) => _write(
      root,
      'native/skotiq_native/device/Cargo.toml',
      _cargo('skotiq_device', ['skotiq_wire_fixtures']),
    ),
    exitCode: 1,
    stderrHas: ['skotiq_device depends on skotiq_wire_fixtures'],
  );

  _case(
    'a backend class test in app code fails',
    (root) => _write(
      root,
      'packages/skotiq_app/lib/screens/darkroom.dart',
      'bool linked(Object backend) => backend is NetworkBackend;\n',
    ),
    exitCode: 1,
    stderrHas: [
      '[backend-class]',
      'packages/skotiq_app/lib/screens/darkroom.dart:1: `is NetworkBackend`',
      'backend.remoteHost?.<role>',
    ],
  );

  _case(
    'a remoteHost read outside the host-role owner fails',
    (root) => _write(
      root,
      'packages/skotiq_app/lib/screens/darkroom.dart',
      'Object? pick(dynamic backend) => backend.remoteHost?.notes;\n',
    ),
    exitCode: 1,
    stderrHas: [
      '[host-store]',
      'packages/skotiq_app/lib/screens/darkroom.dart:1: `remoteHost` read',
      'hostRoleProvider',
    ],
  );

  _case(
    'a linked half handed to a class in core fails, directly or through a '
    'local',
    (root) => _write(
      root,
      'packages/skotiq_core/lib/src/providers/planning_provider.dart',
      'final a = Provider((ref) => ProjectService(\n'
          '  remote: ref.watch(linkedHostPlanningProvider),\n'
          '));\n'
          'final b = Provider((ref) {\n'
          '  final remote = ref.watch(linkedHostCalibrationFramesProvider);\n'
          '  return DarkLibraryNotifier(ref, remote: remote);\n'
          '});\n'
          'final c = Provider((ref) => ref.watch(linkedHostLinkProvider) != null);\n',
    ),
    exitCode: 1,
    stderrHas: [
      '[host-store]',
      'planning_provider.dart:2: a linked half handed to a class',
      'planning_provider.dart:6: a linked half handed to a class',
    ],
  );

  _case(
    'an isRemoteModeProvider read in core beyond the baseline fails',
    (root) => _write(
      root,
      'packages/skotiq_core/lib/src/providers/totals_provider.dart',
      'final t = Provider((ref) =>\n'
          '    ref.watch(isRemoteModeProvider) ? null : 1);\n',
    ),
    exitCode: 1,
    stderrHas: [
      '[remote-mode-read]',
      'totals_provider.dart:2: `isRemoteModeProvider` read',
      'hostRoleProvider',
    ],
  );

  _case('the isRemoteModeProvider declaration, a comment and the app are not '
      'counted', (root) async {
    await _write(
      root,
      'packages/skotiq_core/lib/src/providers/backend_provider.dart',
      '// isRemoteModeProvider: is the host elsewhere\n'
          'final isRemoteModeProvider = Provider<bool>((ref) => false);\n',
    );
    await _write(
      root,
      'packages/skotiq_app/lib/screens/darkroom.dart',
      'final l = Provider((ref) => ref.watch(isRemoteModeProvider));\n',
    );
  }, exitCode: 0);

  _case('the host-role owner and the mirror may read remoteHost', (root) async {
    await _write(
      root,
      'packages/skotiq_core/lib/src/providers/host_role.dart',
      'Object? host(dynamic backend) => backend.remoteHost;\n',
    );
    await _write(
      root,
      'packages/skotiq_core/lib/src/providers/runtime_mirror/mirror.dart',
      'Object? mirror(dynamic backend) => backend.remoteHost?.runtimeMirror;\n',
    );
  }, exitCode: 0);

  _case(
    'a backend class cast fails',
    (root) => _write(
      root,
      'packages/skotiq_core/lib/src/services/files.dart',
      'void f(Object b) { final n = b as FfiBackend; }\n',
    ),
    exitCode: 1,
    stderrHas: ['`as FfiBackend`'],
  );

  _case(
    'a backend class matched as a pattern or by runtimeType fails',
    (root) => _write(
      root,
      'packages/skotiq_app/lib/screens/linked.dart',
      'bool a(Object b) => switch (b) { NetworkBackend() => true, _ => false };\n'
          'bool c(Object b) { if (b case FfiBackend _) return true; return false; }\n'
          'bool d(Object b) => b.runtimeType == DisconnectedBackend;\n',
    ),
    exitCode: 1,
    stderrHas: [
      'linked.dart:1: `NetworkBackend() =>`',
      'linked.dart:2: `case FfiBackend`',
      'linked.dart:3: `runtimeType == DisconnectedBackend`',
    ],
  );

  _case('backend class names in comments, strings, tests and the '
      'backend files pass', (root) async {
    await _write(
      root,
      'packages/skotiq_app/lib/screens/notes.dart',
      '// Not `backend is NetworkBackend`; ask remoteHost.\n'
          "const hint = 'backend is NetworkBackend';\n",
    );
    await _write(
      root,
      'packages/skotiq_app/test/fake_test.dart',
      'bool f(Object b) => b is DisconnectedBackend;\n',
    );
    await _write(
      root,
      'packages/skotiq_core/lib/src/backend/remote_host.dart',
      'bool f(Object b) => b is! NetworkBackend;\n',
    );
  }, exitCode: 0);

  _case(
    'importing another package\'s src/ fails',
    (root) => _write(
      root,
      'packages/skotiq_app/lib/screens/plan.dart',
      "import 'package:skotiq_core/src/providers/plan.dart';\n",
    ),
    exitCode: 1,
    stderrHas: [
      '[src-import]',
      'imports package:skotiq_core/src/providers/plan.dart',
      'Import the package\'s public library',
    ],
  );

  _case(
    'a baselined src/ import passes, a second one of the same file fails',
    (root) async {
      await _baseline(
        root,
        srcImport: {
          'skotiq_app -> package:skotiq_core/src/providers/plan.dart': 1,
        },
      );
      await _write(
        root,
        'packages/skotiq_app/lib/screens/plan.dart',
        "import 'package:skotiq_core/src/providers/plan.dart';\n",
      );
      await _write(
        root,
        'packages/skotiq_app/lib/screens/plan_two.dart',
        "import 'package:skotiq_core/src/providers/plan.dart';\n",
      );
    },
    exitCode: 1,
    stderrHas: ['baseline allows 1 under', 'found 2'],
  );

  _case('a baselined src/ import passes', (root) async {
    await _baseline(
      root,
      srcImport: {
        'skotiq_app -> package:skotiq_core/src/providers/plan.dart': 1,
      },
    );
    await _write(
      root,
      'packages/skotiq_app/lib/moved/deeper/plan.dart',
      "import 'package:skotiq_core/src/providers/plan.dart';\n",
    );
  }, exitCode: 0);

  _case(
    'a new switch over node types fails',
    (root) => _write(
      root,
      'packages/skotiq_app/lib/screens/sequencer/row_color.dart',
      _dartSwitch('rowColor', 8),
    ),
    exitCode: 1,
    stderrHas: [
      '[node-dispatch]',
      'row_color.dart:2: switch over 8 node types',
      'a field of NodeKind',
    ],
  );

  _case('a switch over fewer node types, and the node table, pass', (
    root,
  ) async {
    await _write(
      root,
      'packages/skotiq_app/lib/screens/sequencer/row_color.dart',
      _dartSwitch('rowColor', 7),
    );
    await _write(
      root,
      'packages/skotiq_core/lib/src/models/sequence/sequence_models/node_kind.dart',
      _dartSwitch('describeAll', 10),
    );
  }, exitCode: 0);

  _case(
    'a new `is` chain over node types fails',
    (root) => _write(
      root,
      'packages/skotiq_core/lib/src/services/overhead.dart',
      [
        'class Overhead {',
        '  int secondsFor(Object node) {',
        for (var i = 0; i < 8; i++) '    if (node is N${i}Node) return $i;',
        '    return 0;',
        '  }',
        '}',
      ].join('\n'),
    ),
    exitCode: 1,
    stderrHas: ['overhead.dart:3: `is` chain over 8 node types'],
  );

  _case(
    'a baselined dispatch passes under its declaration name after a move',
    (root) async {
      await _baseline(root, nodeDispatch: {'row_color.dart::rowColor': 1});
      await _write(
        root,
        'packages/skotiq_app/lib/elsewhere/row_color.dart',
        '\n\n\n${_dartSwitch('rowColor', 9)}',
      );
    },
    exitCode: 0,
  );

  _case(
    'a new Rust match over NodeType fails',
    (root) => _write(
      root,
      'native/skotiq_native/sequencer/src/executor/budget.rs',
      [
        'impl Budget {',
        '    fn frames(node: &NodeType) -> u32 {',
        '        match node {',
        for (var i = 0; i < 8; i++) '            NodeType::Kind$i(_) => $i,',
        '            _ => 0,',
        '        }',
        '    }',
        '}',
      ].join('\n'),
    ),
    exitCode: 1,
    stderrHas: ['budget.rs:3: match over 8 NodeType variants'],
  );

  _case(
    'a model importing a provider file fails',
    (root) => _write(
      root,
      'packages/skotiq_core/lib/src/models/hips/survey.dart',
      "import '../../providers/framing_provider.dart' show SurveySource;\n",
    ),
    exitCode: 1,
    stderrHas: [
      '[core-layers]',
      'survey.dart:1: imports src/providers/framing_provider.dart',
      'A value type, enum or pure function that a lower layer needs',
    ],
  );

  _case(
    'a backend file importing the providers barrel or a provider by package '
    'URI fails',
    (root) async {
      await _write(
        root,
        'packages/skotiq_core/lib/src/backend/roles/host_notes.dart',
        "import 'package:skotiq_core/providers.dart';\n",
      );
      await _write(
        root,
        'packages/skotiq_core/lib/src/database/daos/notes_dao.dart',
        "import 'dart:async';\n"
            "export 'package:skotiq_core/src/providers/database_provider.dart';\n",
      );
    },
    exitCode: 1,
    stderrHas: [
      'host_notes.dart:1: imports providers.dart',
      'host_notes.dart:1: imports the providers.dart barrel',
      'notes_dao.dart:2: imports src/providers/database_provider.dart',
    ],
  );

  _case(
    'a lower core layer importing a higher one fails, by file, package URI '
    'or barrel',
    (root) async {
      await _write(
        root,
        'packages/skotiq_core/lib/src/models/site/horizon.dart',
        "import '../../services/scheduler/horizon_profile.dart';\n",
      );
      await _write(
        root,
        'packages/skotiq_core/lib/src/database/daos/targets_dao.dart',
        "import 'package:skotiq_core/src/backend/roles/target_library.dart';\n",
      );
      await _write(
        root,
        'packages/skotiq_core/lib/src/utils/install_migration.dart',
        "import 'package:skotiq_core/services.dart';\n",
      );
      await _write(
        root,
        'packages/skotiq_core/lib/src/errors/error_text.dart',
        "import '../models/errors/server_error.dart';\n",
      );
    },
    exitCode: 1,
    stderrHas: [
      '[core-layers]',
      'horizon.dart:1: imports src/services/scheduler/horizon_profile.dart '
          '(models/ is below services/)',
      'targets_dao.dart:1: imports src/backend/roles/target_library.dart '
          '(database/ is below backend/)',
      'install_migration.dart:1: imports services.dart (utils/ is below '
          'services/)',
      'error_text.dart:1: imports src/models/errors/server_error.dart '
          '(errors/ is below models/)',
      'skotiq_core is layered utils, errors, models, settings, database',
    ],
  );

  _case('a core file importing its own layer or the layers below passes', (
    root,
  ) async {
    await _write(
      root,
      'packages/skotiq_core/lib/src/backend/roles/target_library.dart',
      "import '../../database/database.dart';\n"
          "import '../../models/target.dart';\n"
          "import '../../errors/error_text.dart';\n"
          "import '../../utils/logging_service.dart';\n"
          "import 'device_backend.dart';\n",
    );
    await _write(
      root,
      'packages/skotiq_core/lib/src/settings/store_settings.dart',
      "import '../models/sync/sync_models.dart';\n",
    );
  }, exitCode: 0);

  _case(
    'a service importing providers fails without a baseline entry',
    (root) => _write(
      root,
      'packages/skotiq_core/lib/src/services/night/night_service.dart',
      "import '../../providers/backend_provider.dart';\n",
    ),
    exitCode: 1,
    stderrHas: [
      '[core-layers]',
      'night_service.dart:1: imports src/providers/backend_provider.dart',
    ],
  );

  _case(
    'a service importing Riverpod fails without a baseline entry',
    (root) => _write(
      root,
      'packages/skotiq_core/lib/src/services/night/night_service.dart',
      "import 'package:flutter_riverpod/flutter_riverpod.dart';\n",
    ),
    exitCode: 1,
    stderrHas: [
      '[core-services-riverpod]',
      'night_service.dart:1: imports package:flutter_riverpod/flutter_riverpod.dart',
    ],
  );

  _case(
    'a listed Riverpod service passes; providers and other packages pass',
    (root) async {
      await _baseline(
        root,
        coreServicesRiverpod: {'services/night_service.dart': 1},
      );
      await _write(
        root,
        'packages/skotiq_core/lib/src/services/night/night_service.dart',
        "import 'package:flutter_riverpod/flutter_riverpod.dart';\n"
            "import 'package:meta/meta.dart';\n",
      );
      await _write(
        root,
        'packages/skotiq_core/lib/src/providers/night_provider.dart',
        "import 'package:riverpod/riverpod.dart';\n",
      );
    },
    exitCode: 0,
  );

  _case(
    'a listed service passes up to its count and fails above it',
    (root) async {
      await _baseline(root, coreLayers: {'services/night_service.dart': 1});
      await _write(
        root,
        'packages/skotiq_core/lib/src/services/night/night_service.dart',
        "import '../../providers/backend_provider.dart';\n"
            "import '../../providers/database_provider.dart';\n",
      );
    },
    exitCode: 1,
    stderrHas: ['baseline allows 1 under "services/night_service.dart"'],
  );

  _case('a listed service, providers importing providers, and a '
      'services folder named providers pass', (root) async {
    await _baseline(root, coreLayers: {'services/night_service.dart': 1});
    await _write(
      root,
      'packages/skotiq_core/lib/src/services/night/night_service.dart',
      "import '../../providers/backend_provider.dart';\n"
          "import '../../models/night.dart';\n",
    );
    await _write(
      root,
      'packages/skotiq_core/lib/src/providers/night_provider.dart',
      "import 'backend_provider.dart';\n",
    );
    await _write(
      root,
      'packages/skotiq_core/lib/src/services/weather/radar_service.dart',
      "import 'providers/radar_source.dart';\n",
    );
    await _write(
      root,
      'packages/skotiq_core/lib/src/models/night.dart',
      '// Not `import ../providers/x.dart`.\n',
    );
  }, exitCode: 0);

  _case(
    'a shared widget importing a screen fails, by relative or package URI',
    (root) async {
      await _write(
        root,
        'packages/skotiq_app/lib/widgets/slew_button.dart',
        "import '../screens/imaging/centering_dialog.dart';\n",
      );
      await _write(
        root,
        'packages/skotiq_app/lib/services/capture_controller.dart',
        "import 'package:skotiq_app/screens/imaging/widgets/capture_bar.dart'\n"
            '    show loopSavesFramesProvider;\n',
      );
    },
    exitCode: 1,
    stderrHas: [
      '[app-shared]',
      'slew_button.dart:1: imports screens/imaging/centering_dialog.dart',
      'capture_controller.dart:1: imports '
          'screens/imaging/widgets/capture_bar.dart',
      'is used by two or more features and imports no screen',
    ],
  );

  _case(
    'the host importing a screen fails, in lib and in test',
    (root) async {
      await _write(
        root,
        'apps/desktop/lib/headless_api/handlers/night_handlers.dart',
        "import 'package:skotiq_app/screens/night_control/actions/x.dart';\n"
            "import 'package:skotiq_app/services/night_actions/y.dart';\n",
      );
      await _write(
        root,
        'apps/desktop/test/host/host_test.dart',
        "import 'package:skotiq_app/screens/night_control/data/z.dart';\n",
      );
    },
    exitCode: 1,
    stderrHas: [
      '[host-screens]',
      'night_handlers.dart:1: imports screens/night_control/actions/x.dart',
      'host_test.dart:1: imports screens/night_control/data/z.dart',
      'out of screens/ into services/',
    ],
  );

  _case(
    'the route table, a tour and a shared library with a part in a screen '
    'folder fail when they reach up',
    (root) async {
      await _write(
        root,
        'packages/skotiq_app/lib/router/app_routes.dart',
        "import '../screens/planner/planner_route.dart';\n",
      );
      await _write(
        root,
        'packages/skotiq_app/lib/tours/first_night_entry.dart',
        "import '../router/app_router.dart';\n",
      );
      await _write(
        root,
        'packages/skotiq_app/lib/utils/startup_context.dart',
        "import '../startup/startup_surface_queue.dart';\n"
            "export '../app.dart';\n",
      );
      await _write(
        root,
        'packages/skotiq_app/lib/widgets/image_preview/overlay_painters.dart',
        "part '../../screens/imaging/widgets/overlay_painters/grid.dart';\n",
      );
    },
    exitCode: 1,
    stderrHas: [
      'app_routes.dart:1: imports screens/planner/planner_route.dart',
      'first_night_entry.dart:1: imports router/app_router.dart',
      'startup_context.dart:1: imports startup/startup_surface_queue.dart',
      'startup_context.dart:2: imports app.dart',
      'overlay_painters.dart:1: imports '
          'screens/imaging/widgets/overlay_painters/grid.dart',
    ],
  );

  _case(
    'a snackbar shown outside the feedback helper fails, in the app and in '
    'an app entry package',
    (root) async {
      await _write(
        root,
        'packages/skotiq_app/lib/screens/imaging/capture_panel.dart',
        'void f(BuildContext context) {\n'
            '  ScaffoldMessenger.of(context).showSnackBar(\n'
            "    const SnackBar(content: Text('Saved')),\n"
            '  );\n'
            '}\n',
      );
      await _write(
        root,
        'apps/mobile/lib/screens/pairing_screen.dart',
        'void g(ScaffoldMessengerState messenger) =>\n'
            "    messenger..hideCurrentSnackBar()..showSnackBar(bar);\n",
      );
      await _write(
        root,
        'packages/skotiq_app/lib/screens/darkroom/export_sheet.dart',
        'void h(BuildContext context) {\n'
            "  SkotiqToastHelper.show(context: context, message: 'Exported');\n"
            "  showToast('Exported');\n"
            '}\n',
      );
    },
    exitCode: 1,
    stderrHas: [
      '[app-feedback]',
      'capture_panel.dart:2: calls showSnackBar directly',
      'pairing_screen.dart:2: calls showSnackBar directly',
      'export_sheet.dart:2: shows a toast',
      'export_sheet.dart:3: shows a toast',
      'Where it goes instead: Show it with context.showInfoSnackBar',
    ],
  );

  _case(
    'a failure shown as an info snackbar fails',
    (root) async {
      await _write(
        root,
        'packages/skotiq_app/lib/screens/settings/lists.dart',
        'void f(BuildContext context, ListState state, bool ok) {\n'
            "  context.showInfoSnackBar(state.errorMessage ?? 'Could not save');\n"
            '  context.showInfoSnackBar(\n'
            "    ok ? 'Saved' : 'Discovery failed',\n"
            '  );\n'
            '}\n',
      );
    },
    exitCode: 1,
    stderrHas: [
      'lists.dart:2: shows a failure as an info snackbar',
      'lists.dart:3: shows a failure as an info snackbar',
    ],
  );

  _case('a failure in red and a notice about an error pass', (root) async {
    await _write(
      root,
      'packages/skotiq_app/lib/screens/settings/lists.dart',
      'void f(BuildContext context) {\n'
          "  context.showErrorSnackBar('Could not save');\n"
          "  context.showInfoSnackBar('Error copied to clipboard');\n"
          '}\n',
    );
  }, exitCode: 0);

  _case('the feedback helper, its callers, tests and comments pass', (
    root,
  ) async {
    await _write(
      root,
      'packages/skotiq_app/lib/utils/snackbar_helper.dart',
      'void _show(ScaffoldMessengerState m, SnackBar bar) =>\n'
          '    m.showSnackBar(bar);\n',
    );
    await _write(
      root,
      'packages/skotiq_app/lib/screens/imaging/capture_panel.dart',
      '// Not `ScaffoldMessenger.of(context).showSnackBar(...)`.\n'
          'void f(BuildContext context) =>\n'
          "    context.showInfoSnackBar('Saved');\n",
    );
    await _write(
      root,
      'packages/skotiq_app/test/capture_panel_test.dart',
      'void t(ScaffoldMessengerState m) => m.showSnackBar(bar);\n',
    );
  }, exitCode: 0);

  _case('screens, the router and start-up importing screens, and shared '
      'folders importing each other pass', (root) async {
    await _write(
      root,
      'packages/skotiq_app/lib/screens/imaging/imaging_screen.dart',
      "import '../../widgets/centering_dialog.dart';\n"
          "import '../guiding/guiding_screen.dart';\n",
    );
    await _write(
      root,
      'packages/skotiq_app/lib/router/app_router.dart',
      "import '../screens/imaging/imaging_screen.dart';\n",
    );
    await _write(
      root,
      'packages/skotiq_app/lib/startup/always_on_services.dart',
      "import '../screens/imaging/imaging_screen.dart';\n",
    );
    await _write(
      root,
      'packages/skotiq_app/lib/widgets/centering_dialog.dart',
      "import '../router/app_routes.dart';\n"
          "import '../utils/snackbar_helper.dart';\n"
          "import 'package:skotiq_app/services/mount_command_service.dart';\n"
          "part 'centering_dialog/image_canvas.dart';\n"
          '// Not `import ../screens/imaging/imaging_screen.dart`.\n',
    );
    await _write(
      root,
      'packages/skotiq_app/lib/widgets/centering_dialog/image_canvas.dart',
      "part of '../centering_dialog.dart';\n",
    );
  }, exitCode: 0);

  _case(
    'importing the union barrel fails, and so does bringing it back',
    (root) async {
      await _write(
        root,
        'packages/skotiq_app/lib/screens/night.dart',
        "import 'package:flutter/widgets.dart';\n"
            "import 'package:skotiq_core/skotiq_core.dart';\n",
      );
      await _write(
        root,
        'packages/skotiq_core/lib/skotiq_core.dart',
        "export 'models.dart';\n",
      );
    },
    exitCode: 1,
    stderrHas: [
      '[core-barrels]',
      'night.dart:2: imports package:skotiq_core/skotiq_core.dart, the union '
          'of every layer',
      'lib/skotiq_core.dart:1: skotiq_core.dart is not the barrel of a '
          'lib/src/ directory',
      'skotiq_core has one barrel per lib/src/ directory',
    ],
  );

  _case(
    'a barrel exporting another layer, or exporting with hide, fails',
    (root) => _write(
      root,
      'packages/skotiq_core/lib/models.dart',
      "export 'src/models/night.dart';\n"
          "export 'src/backend/network_backend.dart';\n"
          "export 'src/models/site.dart'\n"
          '    hide HorizonProfile;\n',
    ),
    exitCode: 1,
    stderrHas: [
      'models.dart:2: exports src/backend/network_backend.dart, outside '
          'src/models/',
      'models.dart:3: exports src/models/site.dart with hide',
    ],
  );

  _case(
    'a src file re-exporting another layer fails',
    (root) => _write(
      root,
      'packages/skotiq_core/lib/src/backend/night_backend.dart',
      "import '../models/night.dart';\n"
          "export '../models/night.dart';\n",
    ),
    exitCode: 1,
    stderrHas: [
      'night_backend.dart:2: re-exports src/models/night.dart from backend/',
    ],
  );

  _case(
    'hiding a name of a core barrel fails, on one line or wrapped',
    (root) async {
      await _write(
        root,
        'packages/skotiq_app/lib/screens/night.dart',
        "import 'package:skotiq_core/models.dart' hide ConnectionState;\n",
      );
      await _write(
        root,
        'packages/skotiq_app/test/night_test.dart',
        "import 'package:skotiq_core/models.dart'\n"
            '    hide Night;\n',
      );
    },
    exitCode: 1,
    stderrHas: [
      'lib/screens/night.dart:1: hides a name of the models.dart barrel',
      'test/night_test.dart:1: hides a name of the models.dart barrel',
    ],
  );

  _case('layer barrels, the typed events barrel, show lists, prefixes '
      'and same-layer re-exports pass', (root) async {
    await _write(
      root,
      'packages/skotiq_core/lib/backend.dart',
      "export 'src/backend/network_backend.dart' show NetworkBackend;\n",
    );
    await _write(
      root,
      'packages/skotiq_core/lib/bridge_events.dart',
      "export 'src/backend/bridge_events.dart';\n",
    );
    await _write(
      root,
      'packages/skotiq_core/lib/src/backend/bridge_events.dart',
      "export 'package:skotiq_astro/skotiq_astro.dart' show Angle;\n"
          "export 'network_backend.dart';\n",
    );
    await _write(
      root,
      'packages/skotiq_app/lib/screens/night.dart',
      "import 'package:skotiq_core/backend.dart' show NetworkBackend;\n"
          "import 'package:skotiq_core/bridge_events.dart' as sk_events;\n"
          "import 'package:skotiq_core/models.dart';\n"
          '// Tooltips hide when the pointer leaves.\n',
    );
  }, exitCode: 0);

  _case(
    '--sync-baseline lowers and drops entries and never adds one',
    (root) async {
      await _baseline(
        root,
        srcImport: {
          'skotiq_app -> package:skotiq_core/src/gone.dart': 2,
          'skotiq_app -> package:skotiq_core/src/kept.dart': 3,
        },
      );
      await _write(
        root,
        'packages/skotiq_app/lib/kept.dart',
        "import 'package:skotiq_core/src/kept.dart';\n",
      );
    },
    exitCode: 0,
    args: ['--sync-baseline'],
    after: (root) async {
      final doc =
          jsonDecode(
                await File(
                  '${root.path}/tools/production/architecture_rules_baseline.json',
                ).readAsString(),
              )
              as Map<String, dynamic>;
      final allowed =
          (doc['srcImport'] as Map<String, dynamic>)['allowed']
              as Map<String, dynamic>;
      if (allowed.length != 1 ||
          allowed['skotiq_app -> package:skotiq_core/src/kept.dart'] != 1) {
        throw StateError('synced baseline is $allowed');
      }
    },
  );

  _case(
    'a logger named outside skotiq. fails',
    (root) async {
      await _write(
        root,
        'packages/skotiq_astro/lib/src/catalog.dart',
        "final _log = Logger('CatalogManager');\n"
            'final _quiet = Logger.detached(\'skotiq.Quiet\');\n'
            'final _built = Logger(\n'
            "  ['skotiq', id].join('.'),\n"
            ');\n'
            "final _prefixed = logging.Logger('Catalog');\n",
      );
      await _write(
        root,
        'apps/desktop/lib/host.dart',
        'final _log = Logger("Host");\n',
      );
    },
    exitCode: 1,
    stderrHas: [
      '[leaf-logger]',
      'catalog.dart:1: names a logger outside skotiq.',
      'catalog.dart:2: builds a detached logger',
      'catalog.dart:3: names a logger outside skotiq.',
      'catalog.dart:6: names a logger outside skotiq.',
      'host.dart:1: names a logger outside skotiq.',
      "Where it goes instead: Name it Logger('skotiq.<Name>')",
    ],
  );

  _case('skotiq. loggers, tests and other Logger names pass', (root) async {
    await _write(
      root,
      'packages/skotiq_astro/lib/src/catalog.dart',
      "final _log = Logger('skotiq.CatalogManager');\n"
          'final _wrapped = Logger(\n'
          '  "skotiq.Plugin.\${id}",\n'
          ');\n'
          "final _prefixed = logging.Logger('skotiq.Catalog');\n"
          'final root = logging.Logger.root;\n'
          'Logger _pluginLogger(String id) => _log;\n'
          'final c = ConsolePluginLogger(id);\n'
          "// Logger('Example') in a comment.\n",
    );
    await _write(
      root,
      'packages/skotiq_astro/test/catalog_test.dart',
      "final _log = Logger('CatalogTest');\n",
    );
  }, exitCode: 0);

  _case(
    'an app main that does not start with Log.listen() fails',
    (root) async {
      await _write(
        root,
        'apps/mobile/lib/main.dart',
        'void main() async {\n'
            "  Log.info('Starting', source: 'Main');\n"
            '  Log.listen();\n'
            '}\n',
      );
      await _write(
        root,
        'apps/desktop/lib/main_headless.dart',
        'void main(List<String> args) async {\n'
            '  WidgetsFlutterBinding.ensureInitialized();\n'
            '}\n',
      );
    },
    exitCode: 1,
    stderrHas: [
      '[leaf-logger]',
      'apps/mobile/lib/main.dart:1: main does not start with Log.listen()',
      'main_headless.dart:1: main does not start with Log.listen()',
      'Where it goes instead: Make Log.listen(); the first statement of main.',
    ],
  );

  _case('an app main that starts with Log.listen() passes', (root) async {
    await _write(
      root,
      'apps/mobile/lib/main.dart',
      'void main() async {\n'
          '  // Before anything can log.\n'
          '  Log.listen();\n'
          "  Log.info('Starting', source: 'Main');\n"
          '}\n',
    );
    await _write(
      root,
      'apps/desktop/lib/main_parts/helpers.dart',
      'void main() {}\n',
    );
  }, exitCode: 0);

  _case(
    'a second copy of a helper kept once fails',
    (root) async {
      await _write(
        root,
        'packages/skotiq_planetarium/lib/src/util/aligned_ticker.dart',
        'class AlignedTicker {}\n',
      );
      await _write(
        root,
        'packages/skotiq_app/lib/screens/step.dart',
        'final at = nextLocalTimeOfDay(now, 22, 0);\n',
      );
      await _write(
        root,
        'packages/skotiq_core/lib/src/services/darkroom_build_service.dart',
        'List<List<DbCapturedImage>> _temperatureClusters(\n',
      );
    },
    exitCode: 1,
    stderrHas: [
      '[one-helper]',
      'aligned_ticker.dart:1: keeps its own AlignedTicker',
      'step.dart:1: keeps its own step time of day',
      'darkroom_build_service.dart:1: keeps its own temperature clusters',
      'Where it goes instead: Use AlignedTicker from skotiq_astro',
    ],
  );

  _case('a helper used through its one copy passes', (root) async {
    await _write(
      root,
      'packages/skotiq_astro/lib/src/util/aligned_ticker.dart',
      'class AlignedTicker {}\n'
          'Duration delayToNextBoundary(Duration period) => period;\n',
    );
    await _write(
      root,
      'packages/skotiq_core/lib/src/providers/clock_provider.dart',
      'DateTime next() => nextLocalTimeOfDay(now, 22, 0);\n'
          '// nextLocalTimeOfDay( in a comment.\n',
    );
    await _write(
      root,
      'packages/skotiq_core/lib/src/services/darkroom_build_service.dart',
      'final c = temperatureClusters(frames);\n',
    );
    await _write(
      root,
      'packages/skotiq_app/lib/screens/shell/clock.dart',
      'void start() {\n  timer ??= AlignedTicker(period, tick);\n}\n',
    );
    await _write(
      root,
      'packages/skotiq_app/test/step_test.dart',
      'final at = nextLocalTimeOfDay(now, 22, 0);\n',
    );
  }, exitCode: 0);

  _case(
    'an exposure formatted by hand fails',
    (root) async {
      await _write(
        root,
        'packages/skotiq_app/lib/screens/review/tile.dart',
        r'''
final a = '${sub.exposureDuration.toInt()}s';
final b = '${t.exposureDuration.toStringAsFixed(1)} s';
final c = 'Exposure ${node.durationSecs}s';
final d = 'at $exposure ms';
''',
      );
      await _write(
        root,
        'packages/skotiq_core/lib/src/services/flat_text.dart',
        r'''
final e = '${QuantityFormat.trimmed(p.goal.exposureSeconds)} s x';
final f = 'L sub length set to ${seconds.toStringAsFixed(0)}s by Glover.';
final g = 'nominal duration ${nominal.toStringAsFixed(1)}s but';
''',
      );
    },
    exitCode: 1,
    stderrHas: [
      '[one-helper]',
      'tile.dart:2: formats an exposure by hand',
      'tile.dart:3: formats an exposure by hand',
      'tile.dart:4: formats an exposure by hand',
      'tile.dart:1: formats an exposure by hand',
      'flat_text.dart:1: formats an exposure by hand',
      'flat_text.dart:2: formats an exposure by hand',
      'flat_text.dart:3: formats an exposure by hand',
      'Where it goes instead: Show the exposure with QuantityFormat.exposure',
    ],
  );

  _case('an exposure shown through QuantityFormat.exposure passes', (
    root,
  ) async {
    await _write(root, 'packages/skotiq_app/lib/screens/review/tile.dart', r'''
final a = '${QuantityFormat.exposure(sub.exposureDuration)} · x';
final b = QuantityFormat.exposure(t.exposureDuration, space: false);
final c = 'Frame \${frame} captured (\${exposure.duration}s).';
final d = 'no data for ${limit.inSeconds}s';
final e = '$completedExposures/$totalExposures exposures';
// '${sub.exposureDuration.toInt()}s' in a comment.
''');
    await _write(
      root,
      'packages/skotiq_core/lib/src/services/calibration_master_builder.dart',
      r'''
final n = 'MasterDark_${calibrationMasterNameNumber(exposureSeconds)}s';
''',
    );
    await _write(root, 'packages/skotiq_app/test/tile_test.dart', r'''
final a = '${sub.exposureDuration.toInt()}s';
''');
  }, exitCode: 0);
}

final _scope = File('$repoRoot/$auditScopePath');

/// One case: a clean workspace with [mutate] applied, then the audit run
/// with [args] must exit [exitCode] and print each of [stderrHas].
void _case(
  String name,
  Future<void> Function(Directory root) mutate, {
  required int exitCode,
  List<String> stderrHas = const [],
  List<String> args = const [],
  Future<void> Function(Directory root)? after,
}) {
  test(name, () async {
    final root = scratchDir('arch_rules');
    await _cleanWorkspace(root, _scope);
    await mutate(root);
    final result = await runTool(
      'architecture_rules_audit',
      args,
      workingDirectory: root.path,
      allowFailure: true,
    );
    final output = 'stdout:\n${result.stdout}\nstderr:\n${result.stderr}';
    expect(result.exitCode, exitCode, reason: output);
    for (final text in stderrHas) {
      expect('${result.stderr}', contains(text), reason: output);
    }
    if (after != null) await after(root);
  });
}

const _layers = {
  'packages/skotiq_astro': ('skotiq_astro', <String>[]),
  'packages/skotiq_ui': ('skotiq_ui', ['skotiq_astro']),
  'packages/skotiq_core': ('skotiq_core', ['skotiq_astro']),
  'packages/skotiq_app': (
    'skotiq_app',
    ['skotiq_astro', 'skotiq_core', 'skotiq_ui'],
  ),
  'apps/desktop': ('skotiq_desktop', ['skotiq_app', 'skotiq_core']),
};

Future<void> _cleanWorkspace(Directory root, File scope) async {
  await _write(
    root,
    'docs/production-readiness/audit-scope.yaml',
    await scope.readAsString(),
  );
  for (final MapEntry(key: dir, value: (name, deps)) in _layers.entries) {
    await _write(root, '$dir/pubspec.yaml', _pubspec(name, deps));
    // skotiq_core has a barrel per layer and no library named after it.
    final library = name == 'skotiq_core' ? 'models' : name;
    await _write(root, '$dir/lib/$library.dart', 'library;\n');
  }
  await _write(
    root,
    'packages/skotiq_app/lib/screens/home.dart',
    "import 'package:skotiq_core/models.dart';\n"
        "import 'package:skotiq_ui/skotiq_ui.dart';\n"
        'bool linked(WidgetRef ref) => ref.watch(isRemoteModeProvider);\n',
  );
  await _write(
    root,
    'packages/skotiq_core/lib/src/models/sequence/sequence_models/node_kinds.dart',
    [
      for (var i = 0; i < 10; i++) 'final n$i = NodeKind<N${i}Node>();',
    ].join('\n'),
  );
  await _write(
    root,
    'packages/skotiq_core/lib/src/backend/network_backend.dart',
    'class NetworkBackend {}\n',
  );
  await _write(
    root,
    'native/skotiq_native/device/Cargo.toml',
    _cargo('skotiq_device', []),
  );
  await _write(root, 'native/skotiq_native/device/src/lib.rs', '');
  await _write(
    root,
    'native/skotiq_native/sequencer/Cargo.toml',
    _cargo('skotiq_sequencer', ['skotiq_device']),
  );
  await _write(
    root,
    'native/skotiq_native/sequencer/src/lib.rs',
    [
      'impl NodeType {',
      '    pub fn wire_name(&self) -> &str {',
      '        match self {',
      for (var i = 0; i < 10; i++) '            NodeType::Kind$i(_) => "k$i",',
      '        }',
      '    }',
      '}',
    ].join('\n'),
  );
  await _baseline(root);
}

Future<void> _baseline(
  Directory root, {
  Map<String, int> srcImport = const {},
  Map<String, int> nodeDispatch = const {},
  Map<String, int> coreLayers = const {},
  Map<String, int> coreServicesRiverpod = const {},
}) => _write(
  root,
  'tools/production/architecture_rules_baseline.json',
  jsonEncode({
    'backendClass': {'allowed': <String, Object>{}},
    'srcImport': {'allowed': srcImport},
    'nodeDispatch': {
      'allowed': {
        for (final e in nodeDispatch.entries)
          e.key: {'count': e.value, 'reason': 'self-test'},
      },
    },
    'coreLayers': {
      'allowed': {
        for (final e in coreLayers.entries)
          e.key: {'count': e.value, 'reason': 'self-test'},
      },
    },
    'coreServicesRiverpod': {
      'allowed': {
        for (final e in coreServicesRiverpod.entries)
          e.key: {'count': e.value, 'reason': 'self-test'},
      },
    },
  }),
);

String _dartSwitch(String name, int types) => [
  'String $name(Object node) {',
  '  return switch (node) {',
  for (var i = 0; i < types; i++) "    N${i}Node() => 'n$i',",
  "    _ => 'other',",
  '  };',
  '}',
].join('\n');

/// skotiq_bridge in the workspace, the app depending on it, one reviewed
/// exception (`status_types`), and an app library importing the bridge under
/// [marker].
Future<void> _bridgeImport(Directory root, {required String? marker}) async {
  await _write(
    root,
    'packages/skotiq_bridge/pubspec.yaml',
    _pubspec('skotiq_bridge', []),
  );
  await _write(root, 'packages/skotiq_bridge/lib/skotiq_bridge.dart', '');
  await _write(
    root,
    'packages/skotiq_app/pubspec.yaml',
    _pubspec('skotiq_app', [
      'skotiq_astro',
      'skotiq_core',
      'skotiq_ui',
      'skotiq_bridge',
    ]),
  );
  await _write(
    root,
    'tools/production/bridge_boundary_whitelist.json',
    jsonEncode({
      'allow': [
        {'id': 'status_types', 'reason': 'a display-only bridge enum'},
      ],
    }),
  );
  await _write(
    root,
    'packages/skotiq_app/lib/screens/status.dart',
    [
      if (marker != null) '// bridge-boundary: $marker',
      "import 'package:skotiq_bridge/skotiq_bridge.dart' show Status;",
      '',
    ].join('\n'),
  );
}

String _pubspec(String name, List<String> deps) => [
  'name: $name',
  'environment:',
  "  sdk: '>=3.8.0 <4.0.0'",
  'dependencies:',
  for (final dep in deps) '  $dep:\n    path: ../$dep',
  'dev_dependencies:',
  '  test: any',
  '',
].join('\n');

String _cargo(
  String name,
  List<String> deps, {
  List<String> devDeps = const [],
}) => [
  '[package]',
  'name = "$name"',
  '',
  '[dependencies]',
  'serde = "1"',
  for (final dep in deps) '$dep = { path = "../$dep" }',
  '',
  if (devDeps.isNotEmpty) ...[
    '[dev-dependencies]',
    for (final dep in devDeps) '$dep = { path = "../$dep" }',
    '',
  ],
].join('\n');

Future<void> _write(Directory root, String relative, String content) async {
  final file = File('${root.path}/$relative');
  await file.parent.create(recursive: true);
  await file.writeAsString(content);
}
