/// The codec kit: how a value is written to and read from JSON that crosses
/// the link (REST bodies, socket frames, event data) or is stored as JSON.
/// - Instants: write `toWireTime()` (UTC, `Z`); read with `parseInstant`,
///   naming who wrote an offset-less string ([Offsetless]); `parseWireTime`
///   reads a wire time (offset-less is UTC) as local time.
/// - Strict readers (`required*`/`optional*`, `requiredEnum`) for a body a
///   host or client must send whole: a wrong shape is a [FormatException]
///   naming the row and field. Keys are camelCase; no alias spellings.
/// - Lenient readers (`wire*`) for event data, where an absent field reads
///   as empty. Enum words: `enumFromWire` (the name unless told otherwise).
library;

export 'src/wire/json_fields.dart';
export 'src/wire/wire_enum.dart';
export 'src/wire/wire_time.dart';
export 'src/wire/wire_values.dart';
