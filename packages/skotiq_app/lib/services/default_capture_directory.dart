import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/utils.dart' show DeviceTraits;

/// Makes the folder a first run suggests and returns its path, or null where
/// there is no sensible default (no home directory, a phone).
typedef OnboardingDefaultCaptureDirectory = Future<String?> Function();

/// The pictures folder the XDG user-dirs file in [configDir] names, if any.
String? _xdgPicturesDir(String home, String configDir) {
  final file = File('$configDir/user-dirs.dirs');
  if (!file.existsSync()) return null;
  final match = RegExp(r'^XDG_PICTURES_DIR="(.+)"', multiLine: true)
      .firstMatch(file.readAsStringSync());
  return match?.group(1)?.replaceFirst(r'$HOME', home);
}

/// Makes `Skotiq` inside the pictures folder of [home] (inside [home] itself
/// when it has none) and returns its path. [configDir] is where Linux keeps
/// the user-dirs file that can rename the pictures folder.
@visibleForTesting
Future<String> makeCaptureDirectoryIn(String home, {String? configDir}) async {
  final sep = Platform.pathSeparator;
  final pictures =
      (configDir == null ? null : _xdgPicturesDir(home, configDir)) ??
          '$home${sep}Pictures';
  final parent = await Directory(pictures).exists() ? pictures : home;
  final folder = await Directory('$parent${sep}Skotiq').create(recursive: true);
  return folder.path;
}

/// The capture folder a first run on this computer starts with, made if it is
/// not there yet. Null where there is no sensible default (no home directory,
/// a phone).
Future<String?> prepareDefaultCaptureDirectory() async {
  if (DeviceTraits.current.touchOs) return null;
  final env = Platform.environment;
  final home = env[Platform.isWindows ? 'USERPROFILE' : 'HOME'];
  if (home == null || home.trim().isEmpty) return null;
  return makeCaptureDirectoryIn(
    home,
    configDir:
        Platform.isLinux ? env['XDG_CONFIG_HOME'] ?? '$home/.config' : null,
  );
}

/// No suggestion unless the app installs [prepareDefaultCaptureDirectory]
/// (see `appProviderOverrides`), so a test never makes folders in the home
/// directory of the machine it runs on.
final onboardingDefaultCaptureDirectoryProvider =
    Provider<OnboardingDefaultCaptureDirectory>((ref) => () async => null);
