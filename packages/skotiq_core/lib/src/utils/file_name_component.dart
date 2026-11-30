/// [raw] trimmed, with every character outside `[A-Za-z0-9._-]` replaced by
/// `-`, so it can be a file or directory name on every filesystem and in a
/// URL path. May be empty; callers decide what an empty name means.
String fileNameComponent(String raw) =>
    raw.trim().replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '-');
