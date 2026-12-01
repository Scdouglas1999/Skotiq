import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/app_screen.dart';

/// The screen the operator is looking at, or null on a page that is none of
/// [AppScreen].
///
/// The app's router sets it whenever the location changes. The notification
/// router's in-app banner reads it to keep a notice quiet while the operator
/// is looking at the screen it is about.
final currentScreenProvider = StateProvider<AppScreen?>(
  (ref) => AppScreen.dashboard,
);
