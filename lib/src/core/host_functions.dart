import 'dart:async';
import 'dart:io';

import '../lua/host.dart';
import 'extension_set.dart';
import 'extension_ui.dart';
import 'extensions.dart';
import 'files.dart';
import 'history.dart' show Message;
import 'http.dart';
import 'session_store.dart';
import 'tool_calls.dart';

/// One call of a host function, after the gate checked it.
class HostCall {
  /// The loaded set that [ext] belongs to.
  final ExtensionSet set;
  final Manifest manifest;
  final LuaExtension ext;
  final Map<String, Object?> args;
  HostCall(this.set, this.manifest, this.ext, this.args);
}

/// What the running core does for the host functions that need it.
abstract interface class CoreFunctions {
  ExtensionUi get ui;
  String get dataDir;

  /// Whether `/reload` replaced the extension of [call], so it has no say any more.
  bool isReplaced(HostCall call);

  void emit(HostCall call);
  void startTask(HostCall call);
  void prompt(HostCall call);
  void record(HostCall call);
  Future<String> openSession(HostCall call);

  /// The derived history of the open session.
  List<Message> get history;
  void listChanged(HostCall call);
  bool nameSession(HostCall call);
  bool get cancelled;

  /// The tools that an extension can call, by name: `{name, description, parameters, deferred, finds_deferred}`.
  List<Map<String, Object?>> get tools;

  /// `{tools, notes}`: the deferred tools of one group or of all, after the extensions had time to complete them.
  Future<Map<String, Object?>> deferredTools(HostCall call);

  /// Makes the inner calls that a running tool asks for, and returns their results.
  Future<List<ToolResultData>> runTools(HostCall call);
  Future<void> toolOutput(HostCall call);
  Future<Object?> form(HostCall call);
  Future<String> showImage(HostCall call);

  /// The base64 data of the image [id] in the log of the session, or null.
  String? imageData(String id);
}

/// Declares one host function: the capability it needs, when it works, and what serves it.
class HostFunction {
  /// The capability that an extension must have; null: none.
  final String? capability;

  /// Whether it works while an extension loads. The core does not run yet then.
  final bool worksWhileLoading;

  final FutureOr<Object?> Function(CoreFunctions? core, HostCall call) _serve;

  /// Works at any time.
  HostFunction(FutureOr<Object?> Function(HostCall call) serve, {this.capability})
    : worksWhileLoading = true,
      _serve = ((_, call) => serve(call));

  /// Needs the running core, so it does not work while an extension loads.
  HostFunction.ofCore(FutureOr<Object?> Function(CoreFunctions core, HostCall call) serve, {this.capability})
    : worksWhileLoading = false,
      _serve = ((core, call) => serve(core!, call));

  /// Serves [call]. [core] is null only while an extension loads.
  FutureOr<Object?> serve(CoreFunctions? core, HostCall call) => _serve(core, call);
}

/// Every host function, by the name that the prelude sends. The gate (`checkedCall`) and the dispatch
/// (`ExtensionSet`) both read this table, so den refuses a function that is not in it.
final hostFunctions = <String, HostFunction>{
  'register': HostFunction((call) => call.set.registry.register(call.ext, call.args)),
  'unregister': HostFunction((call) => call.set.registry.unregister(call.ext, call.args)),
  'setting': HostFunction((call) => call.set.setting(call.manifest, call.args['key'], call.args['declare'])),
  'platform': HostFunction((_) => Platform.operatingSystem),
  'executable': HostFunction((_) => Platform.resolvedExecutable),
  'cwd': HostFunction((call) => call.set.cwd),
  'now': HostFunction((_) => DateTime.now().millisecondsSinceEpoch),
  'date': HostFunction((_) => DateTime.now().toIso8601String().substring(0, 10)),

  'emit': HostFunction.ofCore((core, call) => core.emit(call)),
  'task': HostFunction.ofCore((core, call) => core.startTask(call)),
  'record': HostFunction.ofCore((core, call) => core.record(call)),
  'name': HostFunction.ofCore((core, call) => core.nameSession(call)),
  'sleep': HostFunction.ofCore((_, call) => _sleep(call.args['ms'])),
  'cancelled': HostFunction.ofCore((core, _) => core.cancelled),
  'tool.output': HostFunction.ofCore((core, call) => core.toolOutput(call)),
  'tools': HostFunction.ofCore((core, _) => core.tools),
  'deferred_tools': HostFunction.ofCore((core, call) => core.deferredTools(call)),
  'tool.run': HostFunction.ofCore((core, call) => core.runTools(call), capability: 'tools'),
  'prompt': HostFunction.ofCore((core, call) => core.prompt(call), capability: 'prompt'),
  'session.open': HostFunction.ofCore((core, call) => core.openSession(call), capability: 'session.open'),
  'session.history': HostFunction.ofCore((core, _) => core.history),
  for (final name in const ['groups', 'trash', 'trashed', 'restore', 'delete'])
    'sessions.$name': HostFunction.ofCore(
      (core, call) => serveSessions(name, core.dataDir, call.set.procs, call.args),
      capability: 'sessions',
    ),

  'ui.status': HostFunction.ofCore((core, call) => core.ui.status(call.args)),
  'ui.widget': HostFunction.ofCore(
    (core, call) => core.ui.widget(call.ext.name, call.args, replaced: core.isReplaced(call)),
  ),
  'ui.loaded': HostFunction.ofCore(
    (core, call) => core.ui.setLoaded(call.ext.name, call.args, replaced: core.isReplaced(call)),
  ),
  'ui.list_changed': HostFunction.ofCore((core, call) => core.listChanged(call)),
  'ui.insert': HostFunction.ofCore((core, call) => core.ui.insert(call.args)),
  'ui.shows_forms': HostFunction(
    (call) => call.args['background'] == true ? call.set.showsBackgroundForms : call.set.showsForms,
  ),
  'ui.form': HostFunction.ofCore((core, call) => core.form(call)),
  // Reads a file, so the gate confines its `path` too.
  'ui.image': HostFunction.ofCore((core, call) => core.showImage(call), capability: 'fs'),
  'ui.style': HostFunction.ofCore((core, call) => core.ui.style(call.args)),

  'env': HostFunction((call) => call.set.env(call.args['name']), capability: 'env'),
  'secrets': HostFunction((call) => call.set.secrets, capability: 'secrets'),

  // The gate confines the `path` of these for `fs:cwd` and `confine_files`.
  'fs.read': HostFunction((call) => readFile(call.set.cwd, call.args), capability: 'fs'),
  'session.read': HostFunction((call) => readSession(call.set.cwd, call.args), capability: 'fs'),
  'fs.write': HostFunction((call) => writeFile(call.set.cwd, call.args), capability: 'fs'),
  'fs.list': HostFunction((call) => listDirectory(call.set.cwd, call.args), capability: 'fs'),
  'fs.image': HostFunction((call) => call.set.addImage(call.args['path']), capability: 'fs'),
  'fs.temp': HostFunction((call) => call.set.temps.write(call.ext, call.args), capability: 'fs'),

  'proc.spawn': HostFunction((call) => call.set.procs.spawn(call.ext, call.args, call.set.cwd), capability: 'proc'),
  'proc.which': HostFunction((call) => call.set.procs.pathOf('${call.args['cmd']}'), capability: 'proc'),
  'proc.read': HostFunction((call) => call.set.procs.read(call.ext, call.args), capability: 'proc'),
  'proc.write': HostFunction((call) => call.set.procs.write(call.ext, call.args), capability: 'proc'),
  'proc.close_stdin': HostFunction((call) => call.set.procs.closeStdin(call.ext, call.args), capability: 'proc'),
  'proc.kill': HostFunction((call) => call.set.procs.killOne(call.ext, call.args), capability: 'proc'),
  'proc.wait': HostFunction((call) => call.set.procs.wait(call.ext, call.args), capability: 'proc'),

  'http': HostFunction((call) => httpRequest(call.args), capability: 'http'),
  'http.open': HostFunction((call) => call.set.http.open(call.ext, call.args), capability: 'http'),
  'http.read': HostFunction((call) => call.set.http.read(call.ext, call.args), capability: 'http'),
  'http.close': HostFunction((call) => call.set.http.close(call.ext, call.args), capability: 'http'),

  'http.serve': HostFunction((call) => call.set.http.serve(call.ext, call.args), capability: 'http.serve'),
  'http.server_close': HostFunction((call) => call.set.http.closeServer(call.ext, call.args), capability: 'http.serve'),
  'http.respond': HostFunction((call) => call.set.http.respond(call.ext, call.args), capability: 'http.serve'),
  'http.write': HostFunction((call) => call.set.http.write(call.ext, call.args), capability: 'http.serve'),
  'http.finish': HostFunction((call) => call.set.http.finish(call.ext, call.args), capability: 'http.serve'),
};

Future<void> _sleep(Object? ms) async {
  if (ms is! num) throw HostError('den.sleep: ms must be a number');
  await Future<void>.delayed(Duration(milliseconds: ms.toInt()));
}
