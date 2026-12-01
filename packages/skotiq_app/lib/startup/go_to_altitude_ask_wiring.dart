import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/goto_altitude_check.dart';
import 'app_ui_context.dart';

/// The GoTo altitude question shown on the app's own navigator. False when
/// the operator declines or the process has no window.
Override goToAltitudeAskOverride() => goToAltitudeAskProvider.overrideWith((
      ref,
    ) {
      return (question) async {
        final context = appUiContext(ref.read);
        if (context == null) return false;
        return askGoToAltitudeOn(context, question);
      };
    });
