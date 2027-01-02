import '../tui/format.dart' show formatTokens;
import 'rpc.dart';

/// A model as the core names it. Without a [model]: the default of the provider. No [provider]: none is chosen yet.
typedef _Model = ({String? provider, String? model});

/// What the user can choose for a chat in the editor: the model and the thinking level.
///
/// The core changes them only after the running turn, and answers each change with the state of both at that moment. So a
/// choice shows at once here, and stays until the core has it.
class ChatOptions {
  /// [_send] sends a message to the core.
  ChatOptions(this._send);

  final void Function(Map<String, Object?> message) _send;

  /// What the core has.
  _Model _model = (provider: null, model: null);
  var _level = '';

  /// What the user chose and the core does not have yet.
  _Model? _chosenModel;
  String? _chosenLevel;

  List<String> _levels = const [];

  /// The models of all providers that answered so far, as the core lists them.
  List<Map<String, Object?>> _models = const [];

  /// Whether the next prompt has a provider to answer it.
  bool get hasProvider => _model.provider != null;

  /// Handles a [message] of the core. Messages about other things change nothing.
  void received(Map<String, Object?> message) {
    switch (message) {
      case {'type': 'session' || 'model', 'level': final String level}:
        _model = _modelOf(message);
        _level = level;
        if (_chosenModel == _model) _chosenModel = null;
        if (_chosenLevel == level) _chosenLevel = null;
        if (message['levels'] case final List<Object?> levels) _levels = levels.cast();
      case {'type': 'models', 'models': final List<Object?> models}:
        _models = models.cast();
        final isWhole = message['loading'] == null;
        // Its provider went away in a reload, so the core refuses the choice.
        if (isWhole && !_models.map(_modelOf).contains(_chosenModel)) _chosenModel = null;
    }
  }

  /// Sets the option [id] to [value] from the next turn. Throws [RpcError].
  void set(String id, Object? value) {
    if (value is! String) throw const RpcError.invalidParams('"value" must be a string');
    switch (id) {
      case 'model':
        final model = _listed[value];
        if (model == null) throw RpcError.invalidParams('den has no model "$value"');
        final chosen = _modelOf(model);
        if (chosen == (_chosenModel ?? _model)) return;
        _chosenModel = chosen;
        _send({'type': 'model', 'provider': chosen.provider, 'model': chosen.model});
      case 'level':
        if (!_levels.contains(value)) throw RpcError.invalidParams('den has no thinking level "$value"');
        if (value == (_chosenLevel ?? _level)) return;
        _chosenLevel = value;
        _send({'type': 'level', 'level': value});
      default:
        throw RpcError.invalidParams('den has no option "$id"');
    }
  }

  /// The `configOptions` of ACP.
  List<Object?> toJson() => [
    {
      'id': 'model',
      'name': 'Model',
      'category': 'model',
      'type': 'select',
      'currentValue': _valueOf(_chosenModel ?? _model),
      'options': [
        for (final MapEntry(key: value, value: model) in _listed.entries)
          {
            'value': value,
            'name': model['name'] ?? model['model'] ?? model['provider'] ?? 'No model',
            'description': _about(model),
          },
      ],
    },
    {
      'id': 'level',
      'name': 'Thinking',
      'description': 'How much the model thinks before it replies',
      'category': 'thought_level',
      'type': 'select',
      'currentValue': _chosenLevel ?? _level,
      'options': [
        for (final level in _levels) {'value': level, 'name': level},
      ],
    },
  ];

  /// The models to choose from, by their value in ACP. The current one is always there, as ACP wants it: its provider can
  /// answer later, or not list it.
  Map<String, Map<String, Object?>> get _listed {
    final current = _chosenModel ?? _model;
    final listed = {for (final model in _models) _valueOf(_modelOf(model)): model};
    final value = _valueOf(current);
    return {
      if (!listed.containsKey(value)) value: {'provider': current.provider, 'model': current.model},
      ...listed,
    };
  }

  static _Model _modelOf(Map<String, Object?> message) =>
      (provider: message['provider'] as String?, model: message['model'] as String?);

  static String _valueOf(_Model model) => [?model.provider, ?model.model].join('/');

  static String _about(Map<String, Object?> model) => [
    model['provider'] ?? 'Choose one from this list',
    if (model['context_window'] case final int window) formatTokens(window),
  ].join(' · ');
}
