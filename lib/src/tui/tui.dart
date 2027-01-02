import 'dart:async';
import 'dart:math' show max;

import 'package:nocterm/nocterm.dart';

import '../core/commands.dart';
import '../release_notes.dart';
import 'block_view.dart';
import 'copy_area.dart';
import 'form_answer.dart';
import 'form_view.dart';
import 'image_view.dart';
import 'items.dart';
import 'glow_rule.dart';
import 'keymap.dart';
import 'link.dart';
import 'look.dart';
import 'menus.dart';
import 'motion.dart';
import 'prompt_draft.dart';
import 'prompt_editor.dart';
import 'prompt_history.dart';
import 'scroll_thumb.dart';
import 'status.dart';
import 'terminal_images.dart';
import 'theme.dart';
import 'transcript.dart';
import 'transcript_scroll.dart';
import 'widgets.dart';

/// The terminal client. It knows the core only through the client protocol:
/// it reads [messages], writes with [send], and starts from [info] (the
/// `session` message).
///
/// It holds the parts of the screen and gives each its messages and keys:
/// [Transcript] (drawn by [BlockView]), [PromptEditor], [Menus], [WidgetBoard] and [StatusItems].
///
/// Keys: Enter sends, Shift+Enter or Ctrl+J adds a line, Esc cancels the
/// turn, Ctrl+C copies the selected input text, else clears the input, and a
/// second Ctrl+C in a row quits,
/// Ctrl+D on an empty input quits, Ctrl+O opens or closes thinking text and
/// all tool groups and calls, Ctrl+T only thinking text, Shift+Tab sets the next thinking level,
/// Ctrl+P shows or hides the sidebar ([Sidebar]), or the panel of a narrow screen, PageUp/PageDown scroll, Ctrl+Up/Ctrl+Down go to the
/// prompt before or after, Ctrl+Home/Ctrl+End to the oldest or newest text. Up at the start of the input shows the
/// previous prompt of [history], and then Down on the bottom line the next one,
/// then the draft. A click on a group line or a call line opens or
/// closes it; a drag or a double click on any text copies it ([CopyArea]).
/// A `/` opens a popup of the commands, inside a text one of the skills: Up and Down move the mark,
/// Tab completes, Enter runs, Esc closes. After the name of a command it shows what that accepts. An `@` opens one of the files.
/// A form of an extension takes the place of the input ([FormView]); one in the background waits in a row above it until
/// Alt+A. `/keys` changes the keys ([Keymap]); the keys above are the defaults.
class DenTui extends StatefulComponent {
  const DenTui({
    super.key,
    required this.messages,
    required this.send,
    required this.info,
    this.onQuit,
    this.history,
    this.draft,
    this.keymap,
    this.themes,
    this.releaseNotes,
    this.home,
    this.version,
    this.opensLinks = false,
    this.images,
    this.now = DateTime.now,
  });

  final Stream<Map<String, Object?>> messages;
  final void Function(Map<String, Object?> message) send;
  final Map<String, Object?> info;

  /// Called on the second Ctrl+C in a row, or on Ctrl+D when the input is
  /// empty. Default: [shutdownApp].
  final void Function()? onQuit;

  /// The prompts of the working directory. Default: a history in memory.
  final PromptHistory? history;

  /// The unsent prompt of the working directory. Default: it is not kept.
  final PromptDraft? draft;

  /// The keys of the user. Default: the default keys.
  final Keymap? keymap;

  /// The themes to choose from. Default: the built-in ones.
  final Themes? themes;

  /// The changelogs, with what changed since the last start. Default: none.
  final ReleaseNotes? releaseNotes;

  /// The home directory, which the sidebar shows as `~`; null shows full paths.
  final String? home;

  /// The version of den; null for one that is not packaged.
  final String? version;

  /// Whether the terminal opens links; else their URLs show too.
  final bool opensLinks;

  /// The images of the terminal, which its backend has too. Default: each image is a link.
  final TerminalImages? images;

  /// The clock for the time of a turn and the words above the input; a test gives its own.
  final DateTime Function() now;

  @override
  State<DenTui> createState() => _DenTuiState();
}

class _DenTuiState extends State<DenTui> {
  late final StreamSubscription<Map<String, Object?>> _sub;
  late final _transcript = Transcript(version: component.version, home: component.home, now: component.now);
  final _board = WidgetBoard();
  final _status = StatusItems();
  late final _keymap = component.keymap ?? Keymap.memory();
  late final _themes = component.themes ?? Themes.builtIn();
  late final _releaseNotes = component.releaseNotes ?? ReleaseNotes.none();
  late final _images = component.images ?? TerminalImages(asks: false);
  late final _draft = component.draft ?? PromptDraft.memory();
  late final _editor = PromptEditor(
    history: component.history ?? PromptHistory.memory(),
    draft: _draft,
    update: setState,
    onSubmit: _run,
    onCommandsNeeded: () => component.send({'type': 'commands'}),
    onChoicesNeeded: (command, subcommand) {
      if (clientCommands.containsKey(command)) return _ownChoices(command);
      component.send({'type': 'choices', 'command': command, 'subcommand': ?subcommand});
      return null;
    },
    onFilesNeeded: (directory) => component.send({'type': 'files', 'directory': ?directory}),
    home: component.home,
  );
  late final _menus = Menus(
    send: component.send,
    update: setState,
    session: () => _session,
    keymap: _keymap,
    board: _board,
    items: _items,
    options: _options,
    themes: _themes,
    theme: () => _theme,
    note: _transcript.note,
    toolFacts: () => _transcript.toolFacts,
  );

  /// The last `session` message, with each change of the model, the level, the defaults and the name since then.
  late Map<String, Object?> _session;
  Map<String, Object?>? _meter;

  /// From each `session` and `style` message.
  Look _look = Look(null);

  /// The name of the theme, from each `session` and `theme` message.
  String _theme = defaultTheme;

  /// The options of den that change how the screen looks and moves, from each `session` and `theme` message.
  /// `/widgets` shows its changes before it saves them.
  final _options = <String, Object?>{};

  /// A theme that is gone gives the default one.
  Palette get _palette => _themes[_menus.previewedTheme ?? _theme] ?? builtInThemes[defaultTheme]!;

  /// The key that each action of an extension has in the core, such as `alt+v`.
  Map<String, String> _extensionKeys = const {};

  /// The open forms, oldest first. The first one shows in place of the input, once no menu is open. One in the
  /// background counts only while the user is [_answering].
  final _forms = <Map<Object?, Object?>>[];

  /// The view of each form that showed, by the id of the form.
  final _formKeys = <Object?, GlobalKey<FormViewState>>{};

  /// What the user answered so far, by the id of the form.
  final _formAnswers = <Object?, List<FormAnswer>>{};

  /// Whether the user opened the forms in the background.
  bool _answering = false;
  Iterable<Map<Object?, Object?>> get _backgroundForms => _forms.where((form) => form['background'] == true);

  final _scroll = TranscriptScroll();

  /// Whether the transcript follows new output: true at its end, false after
  /// a scroll up.
  bool _following = true;

  /// Whether the sidebar shows on a wide screen, and the panel on a narrow one.
  bool _sidebar = true;
  bool _panel = false;

  /// Whether the last layout had room for the sidebar.
  bool _wide = false;

  /// The user quit, and den still closes.
  bool _quitting = false;

  /// Runs while the `Copied` label shows.
  Timer? _copied;

  /// The last key was Ctrl+C: a second one in a row exits.
  bool _ctrlC = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.isAutoScrollEnabled == _following) return;
      setState(() => _following = _scroll.isAutoScrollEnabled);
    });
    _showSession(component.info);
    _showProblems();
    for (final (:title, :text) in _releaseNotes.news) {
      text == null ? _transcript.note(title, 'dim') : _transcript.blocks.add(Changelog(title, text));
    }
    _restoreDraft();
    _sub = component.messages.listen((m) => setState(() => _receive(m)));
  }

  @override
  void dispose() {
    _sub.cancel();
    _draft
      ..onSaved = null
      ..save();
    _copied?.cancel();
    _editor.dispose();
    _scroll.dispose();
    _menus.dispose();
    super.dispose();
  }

  /// Shows the session in [info] (a `session` message) in place of the old one.
  void _showSession(Map<String, Object?> info) {
    _session = info;
    _images.clear();
    _meter = (info['meter'] as Map?)?.cast<String, Object?>();
    _scroll.scrollToBottom();
    _status.start(info);
    _showDraft();
    _board.start(info);
    _setLook(info['style']);
    _theme = '${info['theme'] ?? defaultTheme}';
    _setOptions(info);
    _setKeys(info['keys']);
    _transcript.start(info);
    _forms.clear();
    _formKeys.clear();
    _formAnswers.clear();
    _answering = false;
    ((info['forms'] as List?) ?? const []).cast<Map<Object?, Object?>>().forEach(_forms.add);
  }

  void _closeForm(Object? id) {
    _forms.removeWhere((form) => form['id'] == id);
    _formKeys.remove(id);
    _formAnswers.remove(id);
    // The next one must not take the input away.
    if (_backgroundForms.isEmpty) _answering = false;
  }

  /// Puts [text] into the text field that has the focus.
  void _insert(String text, String? image) {
    final form = _formKeys.values.map((key) => key.currentState).nonNulls.firstOrNull;
    if (form == null || !form.insert(text, image: image)) _editor.insert(text);
  }

  void _receive(Map<String, Object?> m) {
    switch (m['type']) {
      case 'session':
        _showSession(m);
        // A prompt to edit, after `/tree`; a draft of the user stays.
        if (m['draft'] case final String draft when _editor.text.trim().isEmpty) _editor.replace(draft);
      case 'model' || 'name':
        _session = {..._session, ...m};
      case 'meter':
        _meter = m;
      case 'style':
        _setLook(m['style']);
      case 'theme':
        _session = {..._session, ...m};
        _theme = '${m['theme']}';
        _setOptions(m);
      case 'keys':
        // After `/reload`, which reads the files of the user again too.
        _keymap.load();
        _themes.load();
        _setKeys(m['keys']);
        _showProblems();
      case 'form':
        _forms.add(m);
      case 'form_closed':
        _closeForm(m['id']);
      case 'insert':
        _insert('${m['text']}', m['image'] as String?);
      case 'taken_back':
        if (m['text'] case final String text) _editor.takeBack(text);
      case 'commands':
        _editor.takeCommands(m);
      case 'choices':
        _editor.takeChoices(m);
      case 'files':
        _editor.takeFiles(m);
    }
    // Each takes its own messages and ignores the others.
    _transcript.receive(m);
    _menus.receive(m);
    _board.receive(m);
    _status.receive(m);
  }

  /// Puts the unsent prompt of an earlier den into the input.
  void _restoreDraft() {
    if (_draft.load() case final text when text.isNotEmpty) {
      _editor.replace(text);
      _transcript.hint('draft', 'Restored the unsent prompt.');
    }
    _showDraft();
    _draft.onSaved = () => setState(_showDraft);
  }

  /// Shows whether the draft is on disk.
  void _showDraft() => switch (_draft.problem) {
    final problem? => _status.showOwn('draft', '✎ draft not saved: $problem', color: 'bad'),
    null => _status.showOwn('draft', _draft.saved ? '✎ draft saved' : null),
  };

  void _setLook(Object? style) {
    _look = Look(style);
    _transcript.stamps = _look['reply']?['time'] != false;
  }

  void _setOptions(Map<String, Object?> m) => _options.addAll({'motion': m['motion'], 'icons': m['icons']});

  void _setKeys(Object? keys) {
    final all = [for (final k in (keys as List?) ?? const []) (k as Map).cast<String, Object?>()];
    _extensionKeys = {for (final k in all) '${k['action']}': '${k['key']}'};
    _keymap.extensions = [
      for (final k in all) (id: '${k['action']}', description: '${k['description']}', keys: ['${k['key']}']),
    ];
  }

  /// Shows what is wrong with the keys and the themes of the user.
  void _showProblems() {
    final unknown = _keymap.unknown;
    for (final problem in [
      ..._keymap.problems,
      if (unknown.isNotEmpty) 'keybindings.json: den has no action ${unknown.join(', ')}',
      ..._themes.problems,
      if (_themes[_theme] == null) 'no theme is named $_theme; /theme shows the list',
    ]) {
      _transcript.note('warning: $problem', 'warning');
    }
  }

  /// `/changelog`: shows the releases of the extension [name], or of den when it is empty.
  void _showChangelog(String name) {
    final owner = name.isEmpty ? 'den' : name;
    if (_releaseNotes.of(name) case final text?) {
      return _transcript.blocks.add(Changelog('Changelog of $owner', text));
    }
    _transcript.note('no changelog of $owner', 'dim');
  }

  /// The values that the argument of [command], one of [clientCommands], can have now.
  List<Choice> _ownChoices(String command) {
    switch (command) {
      case 'changelog':
        return [for (final name in _releaseNotes.extensions) Choice(name)];
      case 'theme':
        // The user can have added a file.
        _themes.load();
        return [for (final name in _themes.names) Choice(name, description: _themes.about(name))];
      case 'thinking':
        final levels = (_session['levels'] as List?) ?? const [];
        return [for (final level in levels) Choice('$level', description: _levelMeanings[level])];
      default:
        return const [];
    }
  }

  static const _levelMeanings = {
    'off': 'Answer without thinking',
    'minimal': 'Think as little as possible',
    'low': 'Think a little',
    'medium': 'Think more',
    'high': 'Think hard',
    'xhigh': 'Think as hard as the model can',
  };

  /// Why the command [name] of the TUI does not accept [args]; null when it does, and for a command of the core.
  String? _problemOf(String name, String args) {
    final call = clientCommands[name]?.read(args);
    return call?.problem(call.needsChoices ? _ownChoices(name) : const []);
  }

  /// Sends the prompt or runs the `/command` in [text]; the input stays.
  void _run(String text) {
    // The reply shows also after a scroll up.
    _scroll.scrollToBottom();
    setState(() {
      final command = splitCommand(text);
      if (command == null) {
        _transcript.sentPrompt(text);
        component.send({'type': 'prompt', 'text': text});
        return;
      }
      final (name, args) = (command.name, command.rest?.trim() ?? '');
      if (_problemOf(name, args) case final problem?) return _transcript.note('error: $problem', 'bad');
      if (_menus.run(name, args)) return;
      if (name == 'changelog') return _showChangelog(args);
      _transcript.sentCommand(text, name);
      component.send({'type': 'command', 'name': name, 'args': args});
    });
  }

  /// Copies [text] with OSC 52, which also works over SSH, and shows `Copied` for a moment.
  void _copy(String text) {
    ClipboardManager.copy(text);
    _copied?.cancel();
    setState(() => _copied = Timer(const Duration(seconds: 2), () => setState(() => _copied = null)));
  }

  bool _onKey(KeyboardEvent event) {
    final ctrlCBefore = _ctrlC;
    _ctrlC = event.matches(LogicalKey.keyC, ctrl: true);
    if (_ctrlC) {
      if (_editor.takeSelection() case final selected?) {
        _copy(selected);
        // It copied: the next Ctrl+C clears and does not exit.
        _ctrlC = false;
        return true;
      }
      ctrlCBefore ? _quit() : setState(_editor.clear);
      return true;
    }
    if (_editor.onPopupKey(event)) return true;
    if (_keymap.actionOf(event) case final action?) {
      _act(action);
      return true;
    }
    return _editor.onKey(event) ?? _keymap.isIdle(event);
  }

  /// The keys that a form does not use: those that read the conversation or set the form aside work, and in its text
  /// field those of extensions, which can insert something.
  void _onFormKey(KeyboardEvent event, {required bool inField}) {
    const working = {'app.tools.expand', 'app.thinking.toggle', 'app.widgets.toggle', 'app.form.answer'};
    final action = _keymap.actionOf(event);
    if (action == null) return;
    final works = working.contains(action) || action.startsWith('tui.altScreen.');
    if (works || inField && _extensionKeys.containsKey(action)) _act(action);
  }

  /// Work of the turn before, such as a memory retain, can hold the exit for seconds.
  void _quit() {
    setState(() => _quitting = true);
    _draft.save();
    (component.onQuit ?? shutdownApp)();
  }

  /// Runs the action [id] of [Keymap].
  void _act(String id) {
    switch (id) {
      case 'app.interrupt':
        if (_panel && !_wide) {
          setState(() => _panel = false);
        } else if (_transcript.busy) {
          component.send({'type': 'cancel'});
        }
      case 'app.exit':
        if (_editor.text.isEmpty) _quit();
      case 'app.session.new':
        _run('/new');
      case 'app.session.resume':
        _run('/resume');
      case 'app.session.tree':
        _run('/tree');
      case 'app.session.fork':
        _run('/fork');
      case 'app.model.select':
        _run('/model');
      case 'app.thinking.cycle':
        _menus.nextLevel();
      case 'app.tools.expand':
        setState(_transcript.toggleAll);
      case 'app.thinking.toggle':
        setState(_transcript.toggleThinking);
      case 'app.message.dequeue':
        if (_transcript.canTakeBack) component.send({'type': 'take_back'});
      case 'app.form.answer':
        if (_backgroundForms.isNotEmpty) setState(() => _answering = !_answering);
      case 'app.draft.save':
        _draft.save(force: true);
        if (_draft.problem != null) return;
        setState(
          () => _transcript.hint('draft', _draft.saved ? 'Saved the draft.' : 'The input is empty: no draft to save.'),
        );
      case 'app.widgets.toggle':
        setState(() => _wide ? _sidebar = !_sidebar : _panel = !_panel);
      case 'tui.altScreen.pageUp':
        _scroll.pageUp();
      case 'tui.altScreen.pageDown':
        _scroll.pageDown();
      case 'tui.altScreen.previousPrompt':
        _toPrompt(-1);
      case 'tui.altScreen.nextPrompt':
        _toPrompt(1);
      case 'tui.altScreen.top':
        _scroll.scrollToStart();
      case 'tui.altScreen.bottom':
        _scroll.scrollToBottom();
      case _ when id.startsWith('tui.editor.'):
        _editor.edit(id);
      case _ when id.startsWith('/'):
        _run(id);
      default:
        component.send({'type': 'key', 'key': _extensionKeys[id]});
    }
  }

  void _toPrompt(int step) => _scroll.toBlock(step, [
    for (final (i, block) in _transcript.blocks.indexed)
      if (block is Prompt) i,
  ]);

  /// The first key of the action [id], for a hint; `click` when it has none.
  String _keyHint(String id) => _keymap.keysOf(id).firstOrNull ?? 'click';

  @override
  Component build(BuildContext context) => PaletteScope(
    palette: _palette,
    child: MotionScope(
      motion: Motion.named(_menus.previewedOptions['motion']),
      child: LinkScope(
        opens: component.opensLinks,
        child: ImageScope(
          images: _images,
          child: LayoutBuilder(builder: _screen),
        ),
      ),
    ),
  );

  Component _screen(BuildContext context, BoxConstraints constraints) {
    // Nocterm unmounts what a LayoutBuilder dropped only in the next frame. Until then a timer of a dropped
    // part still ticks, on an element that must not rebuild. So this unmounts it at the end of this frame.
    SchedulerBinding.instance.addPostFrameCallback((_) => NoctermBinding.instance.buildOwner.finalizeTree());
    final width = constraints.maxWidth.toInt();
    final height = constraints.maxHeight;
    final items = [
      for (final item in shownItems(_items(), _board.places))
        if (item.picture == null || width >= wideScreen && height >= pictureHeight) item,
    ];
    _wide = width >= wideScreen;
    final beside = _wide && _sidebar && items.any((i) => ScreenItem.partOf(i.id) != ItemPart.rule);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: _main(items, width, height, beside: beside)),
        if (beside) ...[
          VerticalDivider(color: _palette.line),
          SizedBox(width: sidebarWidth - 1, child: _copyable(_itemParts(items, sidebarWidth - 1, height, fill: true))),
        ],
      ],
    );
  }

  /// All but the sidebar: the conversation, the input, and with no sidebar [beside] it the items in one line.
  Component _main(List<ScreenItem> items, int width, double height, {required bool beside}) {
    final short = items.where((i) => i.short.isNotEmpty).toList();
    final inputWidth = beside ? width - sidebarWidth : width;
    final menu = _menus.current ?? _form(inputWidth - 1, height);
    return Column(
      children: [
        Expanded(child: _conversation()),
        // The picker needs the rows of the panel.
        if (!_wide && _panel && menu == null) ...[
          Divider(color: _palette.line),
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: panelHeight(height).toDouble()),
            child: _copyable(
              _itemParts(
                items,
                width,
                panelHeight(height).toDouble(),
                columns: max(1, width ~/ sidebarWidth),
                fill: false,
              ),
            ),
          ),
        ],
        GlowRule(work: _work, width: inputWidth, showText: _quitting || items.any((i) => i.id == actionItem)),
        // In line with the replies.
        Padding(
          padding: const EdgeInsets.only(left: 1),
          child: menu ?? _editor.field(_onKey, width: inputWidth - 1),
        ),
        Divider(color: _palette.dim),
        if (menu == null)
          if (_editor.popup(_palette) case final rows when rows.isNotEmpty) _copyable(Column(children: rows)),
        if (!beside && short.isNotEmpty)
          _copyable(
            ItemLine(items: short, width: width, open: !_wide && _panel, onTap: () => _act('app.widgets.toggle')),
          ),
      ],
    );
  }

  /// The oldest form that shows now, or null.
  Component? _form(int width, double height) {
    final form = _forms.where((form) => _answering || form['background'] != true).firstOrNull;
    if (form == null) return null;
    final background = form['background'] == true;
    return FormView(
      key: _formKeys.putIfAbsent(form['id'], GlobalKey.new),
      form: form,
      answers: _formAnswers[form['id']] ??= [
        for (final question in form['questions'] as List) FormAnswer(question as Map<Object?, Object?>),
      ],
      asideKey: background ? _keyHint('app.form.answer') : null,
      width: width,
      // The conversation above it has what the question is about.
      maxRows: max(4, height * 2 ~/ 3),
      // The user can press Enter for the text that they type when the form opens.
      marksFirst: background || _editor.text.trim().isEmpty,
      keymap: _keymap,
      // The form stays until `form_closed`: the core can refuse the answer.
      onAnswer: (answer) => component.send({'type': 'form_answer', 'id': form['id'], ...answer}),
      onKey: _onFormKey,
      onQuit: _quit,
    );
  }

  Work get _work => Work(
    shown: _quitting ? 'saving…' : _transcript.work,
    since: _quitting ? null : _transcript.turnStart,
    firstWord: _transcript.firstWord,
    last: _transcript.lastTurn,
    now: component.now,
  );

  List<ScreenItem> _items() => screenItems(
    session: _session,
    meter: _meter,
    widgets: _board.widgets,
    status: _status,
    home: component.home,
    palette: _palette,
    work: _work,
    icons: _menus.previewedOptions['icons'] == true,
  );

  ItemParts _itemParts(List<ScreenItem> items, int width, double height, {int columns = 1, required bool fill}) {
    ItemList list(ItemPart part) => ItemList(
      items: items.where((item) => ScreenItem.partOf(item.id) == part).toList(),
      width: width,
      columns: columns,
      folded: _board.folded,
      onFold: (id) => setState(() => _board.fold(id)),
    );
    return ItemParts(info: list(ItemPart.info), statuses: list(ItemPart.status), height: height, fill: fill);
  }

  /// The transcript, or the page of a menu in its place; under it the prompts that wait.
  Component _conversation() {
    final page = _menus.page;
    return Column(
      children: [
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              CopyArea(
                onCopy: _copy,
                child: ScrollThumb(
                  controller: page != null ? _menus.pageScroll : _scroll,
                  child: page != null ? _renderPage(page) : _renderTranscript(),
                ),
              ),
              if (!_following && page == null) _jumpLabel(),
              if (_copied != null) Positioned(bottom: 0, right: 1, child: Text(' Copied ', style: _labelStyle)),
            ],
          ),
        ),
        if (_queue() case final rows when rows.isNotEmpty) _copyable(Column(children: rows)),
        if (!_answering && _backgroundForms.isNotEmpty) _waitingForms(),
      ],
    );
  }

  Component _renderTranscript() {
    final blocks = _transcript.shown;
    final expandKey = _keyHint('app.tools.expand');
    return ListView.builder(
      controller: _scroll,
      itemCount: blocks.length,
      // One column of left padding; one blank line between blocks and at the end. What an extension added to a
      // prompt stands right under it, and a reply brings its own blank line, for its copy buttons.
      itemBuilder: (context, i) => Padding(
        padding: EdgeInsets.only(
          left: BlockView.isBand(blocks[i]) ? 0 : 1,
          top: blocks[i] is Reply || i > 0 && blocks[i] is Extra && blocks[i - 1] is Prompt ? 0 : 1,
          bottom: i == blocks.length - 1 ? 1 : 0,
        ),
        child: BlockView(
          block: blocks[i],
          look: _look,
          palette: _palette,
          toolFacts: _transcript.toolFacts,
          expandKey: expandKey,
          // The button itself says that it copied.
          onCopy: ClipboardManager.copy,
          update: setState,
        ),
      ),
    );
  }

  Component _renderPage(Component page) => ListView.builder(
    controller: _menus.pageScroll,
    itemCount: 1,
    itemBuilder: (context, _) => Padding(padding: const EdgeInsets.only(left: 1), child: page),
  );

  /// The row for the forms in the background. A click opens them too.
  Component _waitingForms() {
    final count = _backgroundForms.length;
    final waits = count == 1 ? 'a question waits for you' : '$count forms wait for you';
    final key = _keyHint('app.form.answer');
    return GestureDetector(
      onTap: () => _act('app.form.answer'),
      child: Row(
        children: [
          Expanded(
            child: RichText(
              maxLines: 1,
              text: TextSpan(
                children: [
                  TextSpan(
                    text: ' $waits',
                    style: TextStyle(color: _palette.warning),
                  ),
                  TextSpan(
                    text: ' · $key to answer · ${formTitle(_backgroundForms.first)}',
                    style: TextStyle(color: _palette.dim),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// The prompts and commands that wait, above the input: one row for each, under a title that says when they run.
  List<Component> _queue() {
    final queue = _transcript.queue;
    final key = _keymap.keysOf('app.message.dequeue').firstOrNull;
    final hint = key != null && _transcript.canTakeBack ? ' · $key to edit the last prompt' : '';
    final dim = TextStyle(color: _palette.dim);
    Component row(List<TextSpan> spans) => Row(
      children: [
        Expanded(
          child: RichText(maxLines: 1, text: TextSpan(children: spans)),
        ),
      ],
    );
    return [
      for (final (i, (:text, :afterTurn)) in queue.indexed) ...[
        if (i == 0 || queue[i - 1].afterTurn != afterTurn)
          row([
            TextSpan(
              text: ' queued, after this ${afterTurn ? 'turn' : 'step'}',
              style: TextStyle(color: _palette.warning),
            ),
            if (i == 0) TextSpan(text: hint, style: dim),
          ]),
        row([TextSpan(text: '   ${text.split('\n').first}', style: dim)]),
      ],
    ];
  }

  /// Makes the text of a part outside the transcript selectable. Each part has
  /// its own area: in one with the transcript, a drag over the footer would scroll it.
  Component _copyable(Component part) => CopyArea(onCopy: _copy, child: part);

  /// A label over the transcript.
  TextStyle get _labelStyle => TextStyle(color: _palette.onAccent, backgroundColor: _palette.accent);

  /// The label over the last row of the transcript while it does not follow
  /// new output, as in pi. A click on it, or Ctrl+End, goes to the end.
  Component _jumpLabel() {
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          GestureDetector(
            onTap: _scroll.scrollToBottom,
            child: Text(' ↓ Jump to latest message · ${_keyHint('tui.altScreen.bottom')} ', style: _labelStyle),
          ),
        ],
      ),
    );
  }
}
