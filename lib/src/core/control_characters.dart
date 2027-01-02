/// Control characters in text from outside: a file name or a program must not reach the terminal as an escape sequence.
library;

/// All of them, also the tab and the line ends.
final controlCharacters = RegExp(r'[\x00-\x1f\x7f-\x9f]');

final _notOfLines = RegExp(r'[\x00-\x08\x0b-\x1f\x7f-\x9f]');

/// [text] for one line, with a space for each control character.
String oneLine(String text) => text.replaceAll(controlCharacters, ' ');

/// [text] without control characters, but with its tabs and its lines.
String plainLines(String text) => text.replaceAll(_notOfLines, '');
