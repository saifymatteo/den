/// den: a minimal agent harness. The core is a room; extensions furnish it.
library;

export 'src/cli.dart' show runCli;
export 'src/core/command_list.dart' show listKeyProblem;
export 'src/core/core.dart' show Core, shutdownTimeout;
export 'src/core/core_options.dart' show CoreOptions;
export 'src/core/event_log.dart' show Entry, EntryType;
export 'src/core/history.dart' show Message, compactedPath, deriveHistory, summaryPrefix;
export 'src/core/meter.dart' show meter;
export 'src/core/protocol.dart' show clientMessages, coreMessageProblem, coreMessages;
export 'src/tui/prompt_history.dart' show PromptHistory;
export 'src/tui/keymap.dart' show keyActions;
export 'src/tui/format.dart' show ToolFacts, callArgument, formatTokens, groupSummary, skillOf;
export 'src/tui/tui.dart' show DenTui;
