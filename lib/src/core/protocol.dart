/// The client protocol: every message between the core and a client, with its fields.
///
/// A message is a JSON object with a `type`. A client listens to the core, then sends `{type: session}` to start:
/// the answer has all that it needs to show the session.
/// The core checks what a client sends. The tests check what the core sends.
library;

/// Says what is wrong with the [value] of the field [name], or returns null.
typedef Check = String? Function(String name, Object? value);

/// The fields of a message or of an object in it, besides `type`.
typedef Fields = Map<String, Check>;

/// What a client sends, by type.
final clientMessages = <String, Fields>{
  // Asks for `session`.
  'session': {},
  // Joins the running turn, or starts one that ends with `turn_end`.
  'prompt': {'text': _string},
  // Takes back the newest prompt of a client that no turn took yet, to edit it. Gives `taken_back`.
  'take_back': {},
  // Runs a command of `commands`, without the `/`. It ends with `command_end`.
  'command': {'name': _string, 'args': _optional(_string)},
  // Stops the running turn and kills its processes.
  'cancel': {},
  // Runs the handler of a `key` in `keys`, whatever key the user pressed for it.
  'key': {'key': _string},
  // Sets the thinking level, one of `levels` in `session`, from the next provider call. Gives `model`.
  'level': {'level': _string},
  // Switches both from the next turn. Without a model: the default of the provider. Gives `model` and `meter`.
  'model': {'provider': _string, 'model': _optional(_string)},
  // Asks for `sessions`.
  'sessions': {},
  // Asks for `models`.
  'models': {},
  // Asks for `commands`.
  'commands': {},
  // Asks for `choices`: what the argument of a command, or of its subcommand, can be now.
  'choices': {'command': _string, 'subcommand': _optional(_string)},
  // Asks for `list`: the rows of now of a command that gave a list in `command_end`. It works during a turn.
  'list': {'command': _string},
  // Runs an action of that list on the row with this id. It works during a turn. Gives `list`.
  'action': {'command': _string, 'key': _string, 'row': _string},
  // Ends the form with this id; see `form`. The core ignores it when that form is closed already. `submit`: with the
  // answers by the id of the question; a question can be missing. `decline`: the agent goes on without an answer.
  // `cancel`: the turn that waits for the form stops too; none waits for one with `background`. clarify: the user asks
  // for an explanation in place of an answer; the notes say of what.
  'form_answer': {
    'id': _string,
    'action': _oneOf(const ['submit', 'decline', 'cancel']),
    'answers': _optional(
      _mapOf(
        _object({
          // The chosen options, by value: at most one without `multiple`.
          'values': _optional(_listOf(_string)),
          // The answer in the user's own words. Every question takes one, beside the options or in place of them.
          'own': _optional(_words),
          'note': _optional(_words),
          // By the value of the option, also of one that is not chosen.
          'option_notes': _optional(_mapOf(_words)),
        }),
      ),
    ),
    'clarify': _optional(_bool),
  },
  // Asks for `files`. With `directory`, absolute or relative to the working directory: for what is right in it.
  'files': {'directory': _optional(_string)},
  // Asks for `context`.
  'context': {},
  // Asks for `tree`. With `go`, the id of a node: goes there, and gives `session` and `command_end`.
  // `summarize`: the model first sums up what is left.
  'tree': {'go': _optional(_string), 'summarize': _optional(_bool)},
  // Asks for `extensions`. With `set`, such as `{"web": true}`: turns them on or off and reloads. Ends with `command_end`.
  'extensions': {'set': _optional(_mapOf(_bool))},
  // Asks for `settings`. With `set`: saves these options, and reloads for one of an extension. Ends with `command_end`.
  // With `apply: false`, for a menu that is still open: only saves, and gives nothing, except `tools` after a change of
  // the top-level tools. Send all of them again without it when the menu closes.
  'settings': {
    'set': _optional(_listOf(_object({'extension': _string, 'key': _string, 'value': _present}))),
    'apply': _optional(_bool),
  },
  // Saves the order and visibility of the widgets. Gives `widget_places`.
  'widgets': {
    'set': _listOf(_object({'id': _string, 'visible': _bool})),
  },
};

/// What the core sends, by type. An optional field can be null or missing.
final coreMessages = <String, Fields>{
  // The session and all that clients show around it. The answer to `session`; also sent when another session or
  // branch opens: after `/new`, `/resume`, `/fork` and `tree` with `go`.
  'session': {
    'id': _string,
    // The path of the event log.
    'log': _string,
    // Null: none is selected yet.
    'provider': _optional(_string),
    // Null: the default of the provider.
    'model': _optional(_string),
    'level': _string,
    // The thinking levels, from least to most reasoning.
    'levels': _listOf(_string),
    'name': _optional(_string),
    'cwd': _string,
    // The git branch, or null outside git.
    'branch': _optional(_string),
    // The status items by id: text, position and color. See `status`.
    'status': _mapOf(_string),
    'status_positions': _mapOf(_position),
    'status_colors': _mapOf(_string),
    'style': _style,
    // By id; see `widget`.
    'widgets': _mapOf(_widget),
    'widget_places': _places,
    'theme': _string,
    'motion': _string,
    'icons': _bool,
    ..._defaults,
    'keys': _keys,
    'tools': _tools,
    // Null: the user turned it off. See `loaded`.
    'loaded': _optional(_loaded),
    // The open forms, oldest first. See `form`.
    'forms': _listOf(_closed(_form)),
    'meter': _closed(_meter),
    // The entries of the active branch, as in the event log, without records and the messages of `before_turn`. The
    // data of a `compact` entry has all fields of the `compact` message. Only one whose range is not on the branch has
    // just its own: `from`, `to` and `summary`.
    // The answer to `session` always has them. A message that the core sends by itself has them only when the session
    // goes on from an older log or branch.
    'transcript': _optional(_listOf(_object({'id': _string, 'type': _string, 'ts': _optional(_string)}))),
    'warnings': _listOf(_string),
    // The text of the prompt that `tree` went to, to edit it.
    'draft': _optional(_string),
  },
  // The sessions of the directory with the current one, the one used last first. ts: the last prompt or name.
  // parent: the original of a `fork`, or the session that started a `subagent`, by `kind`. Without a kind: the session
  // from which an extension opened this one. It can be missing in the list.
  'sessions': {
    'sessions': _listOf(
      _closed({
        'id': _string,
        'label': _string,
        'ts': _optional(_string),
        'parent': _optional(_string),
        'kind': _optional(_oneOf(const ['fork', 'subagent'])),
      }),
    ),
  },
  // The models of every provider. A provider without a list, or with an empty one, has one item
  // without a model: its default.
  // loading: the providers that did not answer yet. Another message follows for each; the last one has no `loading`.
  'models': {
    'loading': _optional(_listOf(_string)),
    'models': _listOf(
      _closed({
        'provider': _string,
        'model': _optional(_string),
        'name': _optional(_string),
        'context_window': _optional(_int),
      }),
    ),
  },
  // The core and extension commands, sorted, without the `/`. inline: it also works inside a prompt. It has an argument
  // or subcommands; one with neither takes nothing after its name.
  'commands': {
    'commands': _listOf(
      _closed({
        'name': _string,
        'description': _optional(_string),
        'inline': _optional(_bool),
        'argument': _optional(_argument),
        'subcommands': _optional(
          _listOf(_closed({'name': _string, 'description': _string, 'argument': _optional(_argument)})),
        ),
      }),
    ),
  },
  // The answer to `choices`. Empty: it is free text, there is no choice now, or an `error` says why it failed.
  'choices': {
    'command': _string,
    'subcommand': _optional(_string),
    'choices': _listOf(_closed({'value': _string, 'description': _optional(_string)})),
  },
  // The files under the working directory and their directories, sorted, relative to it, with `/` between the parts.
  // A directory ends with `/`. With `directory`, the one that was asked for: only the names in it.
  'files': {'directory': _optional(_string), 'files': _listOf(_string)},
  // origin: `bundled`, a directory or a git source. flag: the command-line flag that decides `enabled`.
  // problem: why an enabled one does not load.
  'extensions': {
    'extensions': _listOf(
      _closed({
        'name': _string,
        'description': _optional(_string),
        'origin': _string,
        'enabled': _bool,
        'flag': _optional(_string),
        'problem': _optional(_string),
      }),
    ),
  },
  // The options that a client can change. extension: `den` for those of the core. The other fields are those of
  // `Option`; the value of a `secret` is only whether it is set.
  // descriptions: what each extension does, by name, for those that say it.
  'settings': {
    'descriptions': _mapOf(_string),
    'settings': _listOf(
      _closed({
        'extension': _string,
        'key': _string,
        'type': _string,
        'label': _string,
        'description': _optional(_string),
        'default': _any,
        'choices': _optional(_listOf(_string)),
        // What den filled the choices with: `extensions` or `providers`.
        'from': _optional(_string),
        'min': _optional(_int),
        'max': _optional(_int),
        'value': _any,
      }),
    ),
  },
  // The entries of all branches. kind: `prompt`, `note` (a prompt of an extension), `reply`, `tool`, `compact` or
  // `branch`. tool: the name of the tool. leaf: the node that the session is at.
  'tree': {
    'nodes': _listOf(
      _closed({
        'id': _string,
        'parent': _optional(_string),
        'kind': _string,
        'text': _string,
        'tool': _optional(_string),
      }),
    ),
    'leaf': _optional(_string),
  },
  // What the model gets, in order. A part `message · <extension>` is what `before_turn` put at that place of the
  // conversation. tokens: an estimate. plain true: the output of tools, which is no Markdown as the other
  // parts are. sent false: no turn ran yet, so what some extensions add is not known.
  'context': {
    'parts': _listOf(_closed({'title': _string, 'text': _string, 'tokens': _int, 'plain': _optional(_bool)})),
    'sent': _bool,
    'meter': _closed(_meter),
  },

  // After a change of the provider, the model or the thinking level. context_window: when den knows it.
  'model': {
    'provider': _optional(_string),
    'model': _optional(_string),
    'level': _string,
    'context_window': _optional(_int),
  },
  // The new name of the session.
  'name': {'name': _string},
  // The tokens in the context. After each provider reply, a compaction and a switch of the model.
  'meter': _meter,

  // A prompt that enters the history.
  'prompt': {
    'text': _string,
    // What to show for a long text.
    'label': _optional(_string),
    // The extension that sent it.
    'from': _optional(_string),
    // What extensions added to it, such as `skill grilling`.
    'notes': _optional(_listOf(_string)),
    // The part of an extension's prompt that the user typed. When it is the whole label, or the text without one, clients
    // show the prompt as one of the user.
    'request': _optional(_string),
    // The running turn took it, so it has no `turn_end` of its own.
    'steered': _bool,
    // A client sent it, but it is a message that `from` received.
    'received': _optional(_bool),
  },
  // The answer to `take_back`: the prompt that does not run any more. Null: none waited.
  'taken_back': {'text': _optional(_string)},
  'text_delta': {'text': _string},
  'thinking_delta': {'text': _string},
  // parent: for an inner call, the id of the call whose tool made it. It starts after that call and ends before it, and
  // several can run at the same time. In the `transcript` its entries are `inner_call` and `inner_result`.
  'tool_call': {'id': _string, 'name': _string, 'input': _any, 'parent': _optional(_string)},
  // A part of the output of a tool that runs.
  'tool_output': {'id': _string, 'text': _string},
  // images: references to images in the session file. parent: see `tool_call`.
  'tool_result': {
    'id': _string,
    'parent': _optional(_string),
    'content': _string,
    'is_error': _bool,
    'images': _optional(_listOf(_closed({'id': _string, 'media_type': _string, 'bytes': _optional(_int)}))),
  },
  // An extension shows the user an image file, at this place of the conversation. path: absolute, and it can have control
  // characters; the file can change or go later. text: always there, for a client that cannot show the image. width and
  // height: the pixels of the upright image. The model does not get it. The `transcript` has it as an entry.
  'shown_image': {'from': _string, 'path': _string, 'text': _string, 'width': _int, 'height': _int},
  // text: the last reply; null when the turn failed. stop_reason: why the provider ended that reply, such as `end_turn`,
  // `max_tokens` or `refusal`. It is missing when the turn failed or was cancelled.
  'turn_end': {'text': _optional(_string), 'stop_reason': _optional(_string)},
  // A summary took the place of the entries `from` to `to`. before and after: the used tokens. prompts and
  // tool_calls: how many it replaced.
  'compact': {
    'from': _string,
    'to': _string,
    'summary': _string,
    'before': _int,
    'after': _int,
    'prompts': _int,
    'tool_calls': _int,
  },
  // text: what to show. list: what to show in place of a text, see [_commandList]. prompted: the command sent a prompt, so a turn follows. failed: an `error` says why.
  'command_end': {
    'name': _string,
    'text': _optional(_string),
    'list': _optional(_commandList),
    'prompted': _optional(_bool),
    'failed': _optional(_bool),
  },
  // What den does now, also inside a turn: it compacts, loads the extensions again, or sums up the branch that `tree`
  // leaves. Without a kind: that is over. A compaction that succeeds sends `compact` before that.
  'work': {
    'kind': _optional(_oneOf(const ['compact', 'reload', 'summary'])),
  },
  // The list of a command as it is now: the answer to `list` and `action`. Without a list, the one before stays. text:
  // what the action wants to show. problem: why the action or the list failed.
  'list': {
    'command': _string,
    'list': _optional(_commandList),
    'text': _optional(_string),
    'problem': _optional(_string),
  },
  // The list of this command changed. A client that shows it asks for `list`.
  'list_changed': {'command': _string},
  // An extension asks the user. Only for a client that can show forms (`CoreOptions.forms`). It answers with
  // `form_answer`. Several forms can be open: a client can show one after another.
  'form': _form,
  // The form with this id is over: it has an answer, or the core closed it, after a cancelled turn, a reload, a change
  // of the session or the branch, or at the exit. It follows each `form`.
  'form_closed': {'id': _string},
  // Also a problem that ends nothing, such as a handler that failed. ends_turn: a turn failed or was cancelled, and its
  // `turn_end` follows.
  'error': {'message': _string, 'ends_turn': _optional(_bool)},

  // A status item of an extension. Without a text: it is gone. color: `#rrggbb` or a name of `colors.dart`.
  'status': {'id': _string, 'text': _optional(_string), 'position': _optional(_position), 'color': _optional(_string)},
  // A widget of an extension; the id is `<extension>/<id>`. Null: it is gone.
  'widget': {'id': _string, 'widget': _optional(_widget)},
  // The choice of the user, in order. A widget that is not in it shows after the others.
  'widget_places': {'places': _places},
  // All sections of `den.ui.style` set so far.
  'style': {'style': _style},
  // The options that a client draws with, after a change of the options and after `/reload`. motion: `full`, `calm` or
  // `off`. icons: whether to show those of a nerd font.
  'theme': {'theme': _string, 'motion': _string, 'icons': _bool, ..._defaults},
  // The new extensions loaded and take the place of the old ones. What commands showed before is out of date. Errors of
  // this reload follow, then `keys`, `tools`, `theme`, `loaded` and `command_end`. A reload that fails does not send it.
  'reload': {},
  // After `/reload`.
  'keys': {'keys': _keys},
  // All loaded tools, after some came or went, such as those of an MCP server, after the user chose other top-level
  // tools, and after `/reload`. It can follow the first call of a new tool.
  'tools': {'tools': _tools},
  // What loaded, after `/reload`. Null: the user turned it off, so what a client shows of it goes.
  'loaded': {'loaded': _optional(_loaded)},
  // Text to put at the cursor of the text field that has the focus: the input, or that of a form. image: the path of the
  // image that the text stands for. In the input, the text is enough: the extension adds the image to the prompt.
  'insert': {'text': _string, 'image': _optional(_string)},
};

/// What follows the name of a command or of a subcommand. choices: it takes only the values that `choices` gives.
final _argument = _closed({
  'name': _string,
  'description': _string,
  'required': _optional(_bool),
  'choices': _optional(_bool),
});

/// The model (`provider/model`) and the thinking level of a new den. Null: those used last.
final _defaults = <String, Check>{'default_model': _optional(_string), 'default_level': _optional(_string)};

final _meter = <String, Check>{'used': _int, 'limit': _int};

/// The keys that extensions take, such as `alt+v`. action: the name for `keybindings.json`.
final _keys = _listOf(_closed({'key': _string, 'action': _string, 'description': _string}));

/// How the calls of each loaded tool show, by the name of the tool (ADR 0045). words: for a count of calls, such as
/// `searched the web`, `time`, `times`. subject: templates for what a call is about. `{name}` stands for the first line
/// of that argument, and the first template whose arguments are all there wins. top_level: its calls
/// always show at the left edge of their group, and no count has them; this is the choice of the user, else that of the
/// extension. open: the result of such a call starts open. A tool without a field has no wish.
final _tools = _mapOf(
  _closed({
    'words': _optional(_closed({'verb': _string, 'one': _string, 'many': _string})),
    'subject': _optional(_listOf(_string)),
    'top_level': _optional(_bool),
    'open': _optional(_bool),
  }),
);

/// What loaded, in order. kind: such as `skills`; `extensions` is always there. from: the directory, the file or the source.
final _loaded = _listOf(
  _closed({
    'kind': _string,
    'items': _listOf(_closed({'name': _string, 'from': _optional(_string)})),
  }),
);

final _places = _listOf(_closed({'id': _string, 'visible': _bool}));

/// Questions of an extension to the user (ADR 0039). from: the extension. A client that cannot show an optional part
/// leaves it out, and an answer without it is valid. There is no field for a secret.
final _form = <String, Check>{
  'id': _string,
  'from': _string,
  'title': _optional(_string),
  // No turn waits for it, so the client lets the user go on. `cancel` then ends only the form.
  'background': _optional(_bool),
  'questions': _listOf(
    _closed({
      'id': _string,
      // A short name for it, such as for a tab.
      'label': _optional(_string),
      // The question itself. It can have several lines.
      'prompt': _string,
      // Whether the user can choose several options.
      'multiple': _optional(_bool),
      'options': _listOf(
        _closed({
          // What the answer has.
          'value': _string,
          // What the user sees.
          'label': _string,
          'description': _optional(_string),
          // A mark only: the client does not choose it for the user.
          'recommended': _optional(_bool),
          // image: the absolute path of a file, which can be gone. text: always there, also in place of the image.
          'preview': _optional(_closed({'text': _string, 'image': _optional(_string)})),
        }),
      ),
    }),
  ),
};

/// What the user wrote into a form. images: files on the computer of the core. The text can be missing beside them.
/// mark: the part of the text that stands for the image, if there is one.
final _words = _object({
  'text': _optional(_string),
  'images': _optional(_listOf(_object({'path': _string, 'mark': _optional(_string)}))),
});

/// `{section: {field: value}}`.
final _style = _mapOf(_mapOf(_any));

/// What `CommandList` gives. empty: what to show when there are no rows. key: `enter`, or `ctrl+` with a letter. confirm:
/// the client asks for a second press of the key, because the action deletes something. A row has the fields of a widget row. The rows of a group, whose name is their heading, stand together.
final _commandList = _closed({
  'title': _string,
  'empty': _optional(_string),
  'rows': _listOf(_closed({'id': _string, 'group': _optional(_string), ..._row})),
  'actions': _listOf(_closed({'key': _string, 'label': _string, 'confirm': _optional(_bool)})),
});

final _row = <String, Check>{
  'mark': _optional(_string),
  'label': _optional(_string),
  'cut': _optional(_oneOf(const ['start', 'end'])),
  'color': _optional(_string),
  'bar': _optional(_number),
  'since': _optional(_int),
  'values': _optional(_listOf(_closed({'text': _string, 'color': _optional(_string)}))),
};

/// What `checkWidget` gives. replaces: the id of the status item with the same data. since: a time in milliseconds.
final _widget = _closed({
  'title': _string,
  'count': _optional(_string),
  'summary': _optional(_string),
  'color': _optional(_string),
  'replaces': _optional(_string),
  'rows': _listOf(_closed(_row)),
});

final _position = _oneOf(const ['left', 'right']);

/// What is wrong with the client message [message], or null. It names the first wrong field, and never its value,
/// which can be a secret. A field that the protocol does not define is no problem. The core reports an unknown type
/// itself.
String? clientMessageProblem(Map<String, Object?> message) {
  final type = message['type'];
  if (type is! String) return 'client message: type must be a string';
  final problem = _firstProblem('', message, clientMessages[type] ?? const {});
  return problem == null ? null : 'client message $type: $problem';
}

/// What is wrong with the core message [message], or null. Here a field that the protocol does not define is a
/// problem, so the definition stays complete.
String? coreMessageProblem(Map<String, Object?> message) {
  final fields = coreMessages[message['type']];
  if (fields == null) return 'unknown core message ${message['type']}';
  final all = {'type': _string, ...fields};
  final problem = _firstProblem('', message, all) ?? _undefined('', message, all);
  return problem == null ? null : 'core message ${message['type']}: $problem';
}

/// The first problem of [fields] in [value]. [prefix] stands before each field name, such as `set[0].`.
String? _firstProblem(String prefix, Map<Object?, Object?> value, Fields fields) {
  for (final MapEntry(key: name, value: check) in fields.entries) {
    final problem = check('$prefix$name', value[name]);
    if (problem != null) return problem;
  }
  return null;
}

/// Names the first field of [value] that is not in [fields].
String? _undefined(String prefix, Map<Object?, Object?> value, Fields fields) {
  final name = value.keys.where((name) => !fields.containsKey(name)).firstOrNull;
  return name == null ? null : '$prefix$name is not defined';
}

String? _string(String name, Object? value) => value is String ? null : '$name must be a string';

String? _bool(String name, Object? value) => value is bool ? null : '$name must be true or false';

String? _int(String name, Object? value) => value is int ? null : '$name must be a whole number';

String? _number(String name, Object? value) => value is num ? null : '$name must be a number';

/// The option decides later which values it accepts; none accepts null.
String? _present(String name, Object? value) => value != null ? null : '$name must have a value';

String? _any(String name, Object? value) => null;

Check _oneOf(List<String> values) =>
    (name, value) => values.contains(value) ? null : '$name must be ${values.join(' or ')}';

Check _optional(Check check) =>
    (name, value) => value == null ? null : check(name, value);

/// An object with names that the protocol does not know, such as `{"web": true}`. Each value passes [check].
Check _mapOf(Check check) => (name, value) {
  if (value is! Map<Object?, Object?>) return '$name must be an object';
  for (final MapEntry(:key, value: item) in value.entries) {
    if (key is! String) return '$name must have strings as names';
    final problem = check('$name.$key', item);
    if (problem != null) return problem;
  }
  return null;
};

Check _listOf(Check check) => (name, value) {
  if (value is! List<Object?>) return '$name must be a list';
  for (final (i, item) in value.indexed) {
    final problem = check('$name[$i]', item);
    if (problem != null) return problem;
  }
  return null;
};

/// An object with [fields]. Others are no problem.
Check _object(Fields fields) =>
    (name, value) =>
        value is Map<Object?, Object?> ? _firstProblem('$name.', value, fields) : '$name must be an object';

/// An object with [fields] and no others.
Check _closed(Fields fields) =>
    (name, value) => _object(fields)(name, value) ?? _undefined('$name.', value! as Map<Object?, Object?>, fields);
