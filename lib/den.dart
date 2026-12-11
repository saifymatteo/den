/// den: a minimal agent harness. The core is a room; extensions furnish it.
library;

export 'src/cli.dart' show runCli;
export 'src/core/core.dart' show Core, CoreOptions;
export 'src/core/event_log.dart' show Entry, EntryType;
export 'src/core/history.dart' show Message, deriveHistory;
export 'src/core/meter.dart' show meter;
export 'src/tui/tui.dart' show DenTui;
