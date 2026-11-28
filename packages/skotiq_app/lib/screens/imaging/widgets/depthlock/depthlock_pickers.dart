import 'package:file_selector/file_selector.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/models.dart' show FrameFiles;

import '../../../../services/host_folders.dart';

/// File choosers DepthLock needs, behind provider seams so a widget test can
/// answer them without a platform dialog (the pattern
/// `defectMapLocalDarkPickerProvider` established).

/// Picks one frame file on the imaging host, a master dark or a master flat,
/// and answers the host's path for it.
typedef DepthLockFilePicker = Future<String?> Function(
  BuildContext context,
  String title,
);

/// Picks any number of saved lights to offer to a goal.
typedef DepthLockFramesPicker = Future<List<String>> Function();

const XTypeGroup _fitsFiles = XTypeGroup(
  label: 'FITS and XISF images',
  extensions: FrameFiles.all,
);

Future<List<String>> _pickFrames() async {
  final files = await openFiles(
    acceptedTypeGroups: const <XTypeGroup>[_fitsFiles],
  );
  return files.map((file) => file.path).toList(growable: false);
}

/// Chooser for a single DepthLock path (master dark / master flat). The
/// host reads the master, so a linked client browses the host's files.
final depthLockFilePickerProvider = Provider<DepthLockFilePicker>(
  (ref) => (context, title) =>
      ref.read(hostFoldersProvider).pickFrameFile(context, title: title),
);

/// Chooser for the frames offered to a goal by hand.
final depthLockFramesPickerProvider = Provider<DepthLockFramesPicker>(
  (ref) => _pickFrames,
);
