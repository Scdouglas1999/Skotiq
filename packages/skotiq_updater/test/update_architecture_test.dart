// The architecture a host reports is how it finds its own manifest, so this
// mapping has to agree with the names the release workflow gives them. A
// phone that reports `arm` where CI wrote `arm64` finds nothing and reports
// itself permanently up to date.

import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_updater/src/services/update_compatibility.dart';
import 'package:path/path.dart' as p;

void main() {
  group('ABI name to manifest architecture', () {
    test('Android ABIs match the names the release workflow uses', () {
      // These three pairs must stay in step with ARCH_FOR_ABI in
      // .github/workflows/release.yml, which names the manifests.
      expect(
        updateArchitectureForAbiName(Abi.androidArm64.toString()),
        'arm64',
      );
      expect(updateArchitectureForAbiName(Abi.androidArm.toString()), 'arm');
      expect(updateArchitectureForAbiName(Abi.androidX64.toString()), 'x64');
    });

    test('a 64-bit ARM host is never read as the 32-bit build', () {
      // `androidArm64` ends with both `arm64` and `arm`; matching `arm` first
      // would hand every modern phone the armeabi-v7a package.
      expect(updateArchitectureForAbiName('androidArm64'), isNot('arm'));
      expect(updateArchitectureForAbiName('linuxArm64'), 'arm64');
      expect(updateArchitectureForAbiName('macosArm64'), 'arm64');
    });

    test('desktop ABIs map to the names CI builds', () {
      expect(updateArchitectureForAbiName(Abi.linuxX64.toString()), 'x64');
      expect(updateArchitectureForAbiName(Abi.windowsX64.toString()), 'x64');
      expect(updateArchitectureForAbiName('linuxIA32'), 'x86');
      expect(updateArchitectureForAbiName('linuxRiscv64'), 'riscv64');
    });

    test('an unknown ABI falls through to the normalizer, not a guess', () {
      expect(
        updateArchitectureForAbiName('fuchsiaSomethingNew'),
        'fuchsiasomethingnew',
      );
    });

    test('this host reports an architecture the manifests could name', () {
      expect(
        currentUpdateArchitecture(),
        isNot(isEmpty),
        reason: 'a host with no architecture can never match a manifest',
      );
    });
  });

  group('platform normalization', () {
    test('the names CI writes are the names hosts report', () {
      expect(normalizeUpdatePlatform('windows'), 'windows');
      expect(normalizeUpdatePlatform('linux'), 'linux');
      expect(normalizeUpdatePlatform('android'), 'android');
      // Dart reports these older spellings on some hosts.
      expect(normalizeUpdatePlatform('win32'), 'windows');
      expect(normalizeUpdatePlatform('darwin'), 'macos');
    });
  });

  group('release workflow', () {
    test('every platform build compiles in the update public key', () {
      // A build verifies manifests only against the key compiled into it via
      // --dart-define. A platform built without it can authenticate nothing,
      // so provisioning the signing key would switch OTA on for that platform
      // in name only: every download refused, forever, with no way to fix it
      // short of a manual reinstall.
      final workflow = repoFile('.github/workflows/release.yml');
      // The desktop builds go through the shared recipe, which hands
      // everything after `--` to flutter.
      const desktopBuilds = {
        'linux':
            r'scripts/build\.dart (?:desktop|flutter|release) linux\b[^\n]*',
        'windows':
            r'scripts/build\.dart (?:desktop|flutter|release) windows\b[^\n]*',
      };
      for (final MapEntry(key: target, value: pattern)
          in desktopBuilds.entries) {
        final builds = RegExp(
          pattern,
        ).allMatches(workflow).map((m) => m.group(0)!).toList();
        expect(
          builds,
          isNotEmpty,
          reason: 'release.yml has no build step for $target',
        );
        for (final line in builds) {
          expect(
            line,
            contains('--dart-define=SKOTIQ_UPDATE_PUBLIC_KEY='),
            reason: '`$line` builds without the update public key',
          );
        }
      }
    });

    test('every Android package is built with the update public key', () {
      // release.yml hands the key to scripts/build_android_ci.py in its
      // environment, and the script runs one flutter build per ABI.
      final workflow = repoFile('.github/workflows/release.yml');
      final step = RegExp(
        r'- name: Build release APKs[^\n]*\n((?:\s{8,}[^\n]*\n)+)',
      ).firstMatch(workflow);
      expect(step, isNotNull, reason: 'release.yml has no Android build step');
      expect(step!.group(1), contains('python3 scripts/build_android_ci.py'));
      expect(
        step.group(1),
        matches(RegExp(r'SKOTIQ_UPDATE_PUBLIC_KEY: \$\{\{ secrets\.')),
        reason: 'the Android build step does not pass the key to the script',
      );

      final script = repoFile('scripts/build_android_ci.py');
      expect(
        script,
        contains('public_key = env.get("SKOTIQ_UPDATE_PUBLIC_KEY", "")'),
      );
      final command = RegExp(
        r'command = \[\s*"flutter", "build", "apk",[^\]]*\]',
      ).firstMatch(script);
      expect(command, isNotNull, reason: 'the script runs no flutter build');
      expect(
        command!.group(0),
        contains('f"--dart-define=SKOTIQ_UPDATE_PUBLIC_KEY={public_key}"'),
      );
      expect(
        RegExp(r'command = \[').allMatches(script),
        hasLength(1),
        reason: 'every APK has to come from the one keyed flutter command',
      );
      // Releases after 9.3.1 build arm64 only.
      expect(script, contains('"arm64-v8a")'), reason: 'arm64 is not built');
      for (final abi in ['armeabi-v7a', 'x86_64']) {
        expect(script, isNot(contains('"$abi")')), reason: '$abi is built');
      }
    });

    test('manifests are verified against the app key before publishing', () {
      // A key pair that does not match, or a packager whose signing payload
      // drifted, publishes fine and is refused by every install afterwards.
      // The check has to run in the publish job, over the flattened assets,
      // before either publish step.
      final workflow = repoFile('.github/workflows/release.yml');
      final publish = workflow.substring(workflow.indexOf('\n  publish:'));
      final verify = publish.indexOf('tool/verify_release_manifests.dart');
      expect(verify, greaterThan(0));
      expect(verify, lessThan(publish.indexOf('Publish release')));
      expect(
        verify,
        lessThan(publish.indexOf('Attach artifacts to existing draft')),
      );
      expect(publish, contains('--require-signed'));
    });
  });
}

/// A file of this repository by its path from the root; tests run from the
/// package folder.
String repoFile(String path) => File(
  p.joinAll([Directory.current.path, '..', '..', ...path.split('/')]),
).readAsStringSync();
