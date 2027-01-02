import '../tui/format.dart' show formatTokens;
import 'rpc.dart';

/// A model as the core names it. Without a [model]: the default of the provider. No [provider]: none is chosen yet.
typedef _Model = ({String? provider, String? model});

/// A choice of the user: of one of the two.
typedef _Choice = ({_Model? model, String? level});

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

  /// What the user chose and the core does not have yet, oldest first. The core takes them in this order.
  final _choices = <_Choice>[];

  _Model get _shownModel => _choices.map((c) => c.model).nonNulls.lastOrNull ?? _model;
  String get _shownLevel => _choices.map((c) => c.level).nonNulls.lastOrNull ?? _level;

  List<String> _levels = const [];

  /// The models of all providers that answered so far, as the core lists them.
  List<Map<String, Object?>> _models = const [];

  /// The models that the core had. A provider need not list them, and the user can want one back.
  final _used = <_Model>{};

  /// Whether the next prompt has a provider to answer it.
  bool get hasProvider => _model.provider != null;

  /// Handles a [message] of the core. Messages about other things change nothing.
  void received(Map<String, Object?> message) {
    switch (message) {
      case {'type': 'session' || 'model', 'level': final String level}:
        _model = _modelOf(message);
        _level = level;
        if (_model.model != null) _used.add(_model);
        // Only the oldest: a newer choice can have the same value.
        if (_choices.firstOrNull case (:final model, level: final chosen) when model == _model || chosen == level) {
          _choices.removeAt(0);
        }
        if (message['levels'] case final List<Object?> levels) _levels = levels.cast();
      case {'type': 'models', 'models': final List<Object?> models}:
        _models = models.cast();
        final providers = {..._models.map((m) => m['provider']), ...?message['loading'] as List<Object?>?};
        // A reload can take a provider away. The core then refuses its models.
        bool isGone(_Model model) => !providers.contains(model.provider);
        _choices.removeWhere((c) => c.model != null && isGone(c.model!));
        _used.removeWhere(isGone);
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
        if (chosen == _shownModel) return;
        _choices.add((model: chosen, level: null));
        _send({'type': 'model', 'provider': chosen.provider, 'model': chosen.model});
      case 'level':
        if (!_levels.contains(value)) throw RpcError.invalidParams('den has no thinking level "$value"');
        if (value == _shownLevel) return;
        _choices.add((model: null, level: value));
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
      'currentValue': _valueOf(_shownModel),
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
      'currentValue': _shownLevel,
      'options': [
        for (final level in _levels) {'value': level, 'name': level},
      ],
    },
  ];

  /// The models to choose from, by their value in ACP. The current one is always there, as ACP wants it: its provider can
  /// answer later, or not list it.
  Map<String, Map<String, Object?>> get _listed {
    final listed = {for (final model in _models) _valueOf(_modelOf(model)): model};
    return {
      for (final model in {_shownModel, ..._used})
        if (!listed.containsKey(_valueOf(model))) _valueOf(model): {'provider': model.provider, 'model': model.model},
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
