/// What the user has answered so far to one question of a form. [FormView] changes it, and [toJson] gives the fields of
/// `form_answer`.
class FormAnswer {
  FormAnswer(this.question);

  /// A question of the `form` message.
  final Map<Object?, Object?> question;

  /// The path of each image that the user put into a text, by the mark that stands for it. A text without the mark has
  /// no image.
  final images = <String, String>{};

  final _chosen = <String>{};

  /// The text of the user's own answer. It stays when the user chooses an option after all.
  String own = '';
  bool _ownChosen = false;

  String note = '';

  /// By the value of the option.
  final optionNotes = <String, String>{};

  bool get multiple => question['multiple'] == true;
  List<Map<Object?, Object?>> get options => (question['options'] as List).cast();
  bool get ownChosen => _ownChosen && own.trim().isNotEmpty;
  bool get answered => _chosen.isNotEmpty || ownChosen;

  /// Whether the user loses something when the form goes.
  bool get touched => answered || [own, note, ...optionNotes.values].any((text) => text.trim().isNotEmpty);

  bool isChosen(String value) => _chosen.contains(value);

  void choose(String value) {
    if (!multiple) {
      _chosen.clear();
      _ownChosen = false;
    }
    _chosen.add(value);
  }

  void toggle(String value) => isChosen(value) ? _chosen.remove(value) : choose(value);

  void chooseOwn() {
    if (!multiple && own.trim().isNotEmpty) _chosen.clear();
    _ownChosen = true;
  }

  /// Without what the user left empty.
  Map<String, Object?> toJson() {
    final notes = {
      for (final MapEntry(key: value, value: text) in optionNotes.entries)
        if (text.trim().isNotEmpty) value: _words(text),
    };
    return {
      // In the order of the options.
      if (_chosen.isNotEmpty)
        'values': [
          for (final option in options)
            if (isChosen('${option['value']}')) option['value'],
        ],
      if (ownChosen) 'own': _words(own),
      if (note.trim().isNotEmpty) 'note': _words(note),
      if (notes.isNotEmpty) 'option_notes': notes,
    };
  }

  /// [text] with its images in the order of their marks. Marks alone are no text.
  Map<String, Object?> _words(String text) {
    final marks = images.keys.where(text.contains).toList()..sort((a, b) => text.indexOf(a).compareTo(text.indexOf(b)));
    final rest = marks.fold(text, (rest, mark) => rest.replaceAll(mark, ''));
    final hasText = rest.trim().isNotEmpty;
    return {
      if (hasText) 'text': text.trim(),
      if (marks.isNotEmpty)
        'images': [
          for (final mark in marks) {'path': images[mark], if (hasText) 'mark': mark},
        ],
    };
  }
}
