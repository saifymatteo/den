import '../lua/host.dart';
import 'confine.dart';
import 'extensions.dart';
import 'host_functions.dart';

/// `fs:cwd` grants the `fs` host functions, limited to the working directory.
const _fsCwd = 'fs:cwd';

bool _granted(Manifest manifest, String? capability) =>
    capability == null ||
    manifest.capabilities.contains(capability) ||
    capability == 'fs' && manifest.capabilities.contains(_fsCwd);

/// Whether the `fs` functions of [manifest] stay inside the working directory: it has only `fs:cwd`,
/// or the option [confineFiles] is on and it is one of those that the option counts for.
bool _isConfined(Manifest manifest, {required bool confineFiles}) =>
    !manifest.capabilities.contains('fs') || manifest.confinable && confineFiles;

/// The gate before each host function: returns the function [op] of [hostFunctions], and the [args] that it may use
/// for the extension of [manifest]. For one that must stay inside [cwd], `path` becomes the real path.
/// Throws [HostError] when den does not declare [op], when the manifest does not grant it, when it does not work
/// while an extension loads ([loading]), or when the path is outside [cwd].
(HostFunction, Map<String, Object?>) checkedCall(
  Manifest manifest,
  String op,
  Map<String, Object?> args, {
  required bool loading,
  required String cwd,
  required bool confineFiles,
}) {
  final function = hostFunctions[op];
  if (function == null) throw HostError('${manifest.name}: unknown host function "$op"');
  final capability = function.capability;
  if (!_granted(manifest, capability)) throw HostError('${manifest.name}: $op needs the "$capability" capability');
  if (loading && !function.worksWhileLoading) throw HostError('$op does not work while an extension loads');
  final path = args['path'];
  if (capability != 'fs' || path is! String) return (function, args);
  if (!_isConfined(manifest, confineFiles: confineFiles)) return (function, args);
  final real = confine(path, cwd);
  if (real == null) throw HostError('den.$op: $path is outside the working directory');
  return (function, {...args, 'path': real});
}
