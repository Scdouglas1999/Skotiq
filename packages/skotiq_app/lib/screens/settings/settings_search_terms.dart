import '../connection/work_locally.dart' show canWorkLocally;
import 'settings_search_index.g.dart';

/// The terms [key]'s section offers to this device's Settings search. The
/// phone app's own rows are offered only where they are shown.
List<String> settingsSearchTerms(String key) => [
      ...?kSettingsSearchTerms[key],
      if (!canWorkLocally) ...?kSettingsSearchPhoneTerms[key],
    ];

/// The sections with terms in this device's Settings search.
Set<String> settingsSearchKeys() => {
      ...kSettingsSearchTerms.keys,
      if (!canWorkLocally) ...kSettingsSearchPhoneTerms.keys,
    };
