import '../lua/host.dart';
import 'confine.dart';
import 'extensions.dart';

/// Host functions each capability grants. `register`, `emit`, `ui.status`, `ui.style`, `ui.widget`, `ui.insert`, `record`,
/// `name`, `platform`, `cwd`, `date`, `now`, `sleep`, `task`, `unregister`, `cancelled` and `tool.output` need none.
const _capabilityOf = {
  'fs.read': 'fs',
  'fs.write': 'fs',
  'fs.list': 'fs',
  'fs.image': 'fs',
  'fs.temp': 'fs',
  'env': 'env',
  'http': 'http',
  'prompt': 'prompt',
  'secrets': 'secrets',
};

/// `fs:cwd` grants the `fs` host functions, limited to the working directory.
const _fsCwd = 'fs:cwd';

/// Host functions with a prefix, such as `proc.spawn`, need the prefix as capability.
String? _capability(String op) => switch (op) {
  _ when op.startsWith('proc.') => 'proc',
  'http.open' || 'http.read' || 'http.close' => 'http',
  _ when op.startsWith('http.') => 'http.serve',
  _ => _capabilityOf[op],
};

bool _granted(Manifest manifest, String op) {
  final needed = _capability(op);
  if (needed == 'fs' && manifest.capabilities.contains(_fsCwd)) return true;
  return needed == null || manifest.capabilities.contains(needed);
}

/// Whether the `fs` functions of [manifest] stay inside the working directory: it has only `fs:cwd`,
/// or the option [confineFiles] is on and it is one of those that the option counts for.
bool _isConfined(Manifest manifest, {required bool confineFiles}) =>
    !manifest.capabilities.contains('fs') || manifest.confinable && confineFiles;

/// The gate before each host function: returns the [args] that the function [op] may use for the extension of
/// [manifest]. For one that must stay inside [cwd], `path` becomes the real path.
/// Throws [HostError] when the manifest does not grant [op], or when the path is outside [cwd].
Map<String, Object?> checkedArgs(
  Manifest manifest,
  String op,
  Map<String, Object?> args, {
  required String cwd,
  required bool confineFiles,
}) {
  if (!_granted(manifest, op)) throw HostError('${manifest.name}: $op needs the "${_capability(op)}" capability');
  final path = args['path'];
  if (_capabilityOf[op] != 'fs' || path is! String) return args;
  if (!_isConfined(manifest, confineFiles: confineFiles)) return args;
  final real = confine(path, cwd);
  if (real == null) throw HostError('den.$op: $path is outside the working directory');
  return {...args, 'path': real};
}
