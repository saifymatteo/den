import '../core/confine.dart' show expandHome;

/// A path that the popup of `@` offers: its last part [name], the directory [parent] that it is in, and the [text]
/// that goes into the input. The name of a directory ends with `/`.
typedef FileChoice = ({String name, String parent, String text});

/// The `@file` that the user types, with the rules of pi: what it asks for, and which paths match it in which order.
class FileQuery {
  FileQuery._(this._quoted, this._path, this.directory);

  /// Reads [word], which starts with `@`. A `~` at the start of its path stands for [home].
  factory FileQuery(String word, {String? home}) {
    final quoted = word.startsWith('@"');
    // The tools do not know `~`, so the prompt gets the full path.
    final path = expandHome(word.substring(quoted ? 2 : 1), home?.replaceAll(r'\', '/'));
    return FileQuery._(quoted, path, _outside.hasMatch(path) ? path.substring(0, path.lastIndexOf('/') + 1) : null);
  }

  /// The start of a path that the list of the working directory does not have.
  static final _outside = RegExp(r'^(?:~|\.\.?|[A-Za-z]:)?/');

  /// The `@file` at the end of a text: at its start or after a space, a quote or `=`, also behind opening brackets or a
  /// backtick. In quotes it can have spaces.
  static final _atEnd = RegExp(r'''(?:^|[\s"'=])[(\[{<`]*(@"[^"\n]*|@[^\s"]*)$''');

  /// The `@file` that ends [text], or null.
  static String? wordIn(String text) => _atEnd.firstMatch(text)?[1];

  /// Whether the user opened a quote.
  final bool _quoted;
  final String _path;

  /// The directory to list, ending with `/`, when the path leaves the working directory; null: the files under that.
  final String? directory;

  /// The [files] that match. They are relative to [directory], or to the working directory. The best score comes first,
  /// then the upper directories, then the shorter path.
  List<FileChoice> choices(List<String> files) {
    var typed = _path.substring(directory?.length ?? 0).toLowerCase();
    var candidates = files;
    // After the name of a directory only what is in it counts.
    final scope = typed.substring(0, typed.lastIndexOf('/') + 1);
    if (scope.isNotEmpty) {
      final inside = files.where((path) => path.toLowerCase().startsWith(scope)).toList();
      if (inside.isNotEmpty) {
        typed = typed.substring(scope.length);
        candidates = inside.where((path) => path.length > scope.length).toList();
      }
    }
    final found = [
      for (final path in candidates)
        if (_score(path.toLowerCase(), typed) case final score when score > 0)
          (path: path, score: score, depth: '/'.allMatches(path.substring(0, _nameStart(path))).length),
    ];
    found.sort((a, b) {
      if (a.score != b.score) return b.score.compareTo(a.score);
      if (a.depth != b.depth) return a.depth.compareTo(b.depth);
      final byLength = a.path.length.compareTo(b.path.length);
      return byLength != 0 ? byLength : a.path.compareTo(b.path);
    });
    return [for (final (:path, score: _, depth: _) in found) _choice(path)];
  }

  FileChoice _choice(String path) {
    final full = '${directory ?? ''}$path';
    final nameStart = _nameStart(full);
    return (
      name: full.substring(nameStart),
      parent: full.substring(0, nameStart),
      // Quotes show where a path with spaces ends.
      text: _quoted || full.contains(RegExp(r'\s')) ? '@"$full"' : '@$full',
    );
  }

  /// How well [path] matches [typed], both in lower case; 0 when it does not. A directory comes before a file.
  static int _score(String path, String typed) {
    if (typed.isEmpty) return 1;
    final isDirectory = path.endsWith('/');
    final name = path.substring(_nameStart(path), isDirectory ? path.length - 1 : null);
    final score = name == typed
        ? 100
        : name.startsWith(typed)
        ? 80
        : name.contains(typed)
        ? 50
        : path.contains(typed)
        ? 30
        : 0;
    return isDirectory && score > 0 ? score + 10 : score;
  }

  /// Where the last part of [path] starts; that of a directory ends with `/`.
  static int _nameStart(String path) => path.length < 2 ? 0 : path.lastIndexOf('/', path.length - 2) + 1;
}
