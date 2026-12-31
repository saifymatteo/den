import 'dart:io';

import 'bundled.g.dart' show denModules, editorTypes;
import 'core/extensions.dart';
import 'core/settings.dart' show schemaUrl;
import 'extension_commands.dart' show extensionName;

/// The files of `.types/`, by path with `/`: the types of den. The den modules are their own types.
final typeFiles = {
  ...editorTypes,
  for (final MapEntry(:key, :value) in denModules.entries) '${key.replaceFirst('.', '/')}.lua': value,
};

/// Windows keeps these names for devices, so an extension with one of them cannot go there.
final _device = RegExp(r'^(con|prn|aux|nul|com\d|lpt\d)$');

/// `den new`: makes the extension [name] in the directory [parent], with a tool, a test and the types for editors.
/// In the root of a collection, the types go there, for all its extensions. It never changes a file that exists.
/// Returns the exit code.
int newExtension(String name, String parent, {required StringSink out, required StringSink err}) {
  final inCollection = File('$parent/collection.json').existsSync();
  final dir = '$parent/$name';
  try {
    if (_problem(name, dir, inCollection: inCollection) case final problem?) {
      err.writeln('den: $problem');
      return 1;
    }
    _template(name).forEach((path, text) => _create('$dir/$path', text));
    final editorRoot = inCollection ? parent : dir;
    _editorFiles.forEach((path, text) {
      final full = '$editorRoot/$path';
      if (FileSystemEntity.typeSync(full, followLinks: false) == FileSystemEntityType.notFound) _create(full, text);
    });
  } on FileSystemException catch (e) {
    err.writeln('den: $e');
    return 1;
  }
  out.writeln('created $name: a tool, its test and the types for your editor');
  if (inCollection) out.writeln('add "$name" to "extensions" in collection.json, so that it belongs to the collection');
  out.writeln('  den test ./$name         runs the test');
  out.writeln('  den --extension ./$name  starts den with the tool');
  return 0;
}

/// Why den cannot make the extension [name] in [dir]; null when it can.
String? _problem(String name, String dir, {required bool inCollection}) {
  if (!extensionName.hasMatch(name)) {
    return 'bad extension name "$name": use small letters, digits, "-" and "_", with a letter or a digit first';
  }
  if (_device.hasMatch(name)) return 'Windows does not allow a directory "$name"; choose another name';
  if (inCollection && name == 'lib') return '"lib" is the place of the shared modules of a collection';
  if (ExtensionSource.bundled().any((e) => e.manifest.name == name)) {
    return 'den has an extension "$name", and yours would replace it; choose another name';
  }
  return switch (FileSystemEntity.typeSync(dir, followLinks: false)) {
    FileSystemEntityType.notFound => null,
    FileSystemEntityType.directory => Directory(dir).listSync().isEmpty ? null : 'the directory "$name" is not empty',
    _ => '"$name" exists and is no directory',
  };
}

/// Writes a new file. Throws when it exists.
void _create(String path, String text) => File(path)
  ..createSync(recursive: true, exclusive: true)
  ..writeAsStringSync(text);

final _editorFiles = {
  '.luarc.json': '''
{
  "runtime.version": "Lua 5.4",
  "runtime.builtin": { "io": "disable", "os": "disable", "debug": "disable", "package": "disable" }
}
''',
  for (final MapEntry(:key, :value) in typeFiles.entries) '.types/$key': value,
};

/// The files of a new extension, by path. docs/extensions.md shows those of `shout`, and a test compares them.
Map<String, String> _template(String name) => {
  'extension.json':
      '''
{
  "\$schema": "${schemaUrl('extension')}",
  "name": "$name",
  "description": "Tool: writes a text in capital letters",
  "version": "0.1.0"
}
''',
  'init.lua':
      '''
den.tool({
  name = "$name",
  description = "Write a text in capital letters. Use it when the user wants to shout.",
  parameters = {
    type = "object",
    properties = {
      text = { type = "string", description = "The text to shout" },
    },
    required = { "text" },
  },
  run = function(input)
    if type(input.text) ~= "string" or input.text == "" then error("$name: text is required", 0) end
    return input.text:upper() .. "!"
  end,
})
''',
  'test/${name}_test.lua':
      '''
local test = require("den.test")

test("shouts the text", function()
  test.equal(test.tool("$name", { text = "hi" }).content, "HI!")
end)

test("needs a text", function()
  local result = test.tool("$name", {})
  test.equal(result, { content = "$name: text is required", is_error = true })
end)

test("the model shouts", function()
  test.replies({
    { tool_calls = { { id = "1", name = "$name", input = { text = "hi" } } } },
    { text = "Done." },
  })
  test.equal(test.prompt("Shout hi"), "Done.")
  test.equal(test.messages("tool_result")[1].content, "HI!")
end)
''',
};
