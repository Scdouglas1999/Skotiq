import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The section Settings > Notifications shows for the alerts that reach this
/// phone: the switches the linked host keeps for it. The phone app supplies
/// it; null elsewhere shows nothing.
final phoneAlertSettingsSectionProvider = Provider<Widget?>((_) => null);
