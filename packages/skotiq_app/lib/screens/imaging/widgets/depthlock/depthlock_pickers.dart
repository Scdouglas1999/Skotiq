import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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

/// Picks any number of saved lights on the imaging host to offer to a goal,
/// and answers the host's paths for them.
typedef DepthLockFramesPicker = Future<List<String>> Function(
  BuildContext context,
);

/// Chooser for a single DepthLock path (master dark / master flat). The
/// host reads the master, so a linked client browses the host's files.
final depthLockFilePickerProvider = Provider<DepthLockFilePicker>(
  (ref) => (context, title) =>
      ref.read(hostFoldersProvider).pickFrameFile(context, title: title),
);

/// Chooser for the frames offered to a goal by hand.
final depthLockFramesPickerProvider = Provider<DepthLockFramesPicker>(
  (ref) => (context) => ref
      .read(hostFoldersProvider)
      .pickFrameFiles(context, title: 'Offer frames to the goal'),
);
