import 'dart:convert';
import 'dart:io';

import 'package:den/src/core/extensions.dart';
import 'package:den/src/core/settings.dart';
import 'package:den/src/extension_commands.dart' show extensionName;
import 'package:den/src/tui/keymap.dart';
import 'package:den/src/tui/theme.dart';

/// Writes the JSON schemas of the files that people edit into `schemas/`. Editors use them to complete and to check.
/// What den knows, such as its options, keys and colors, comes from the code. Run: dart run tool/schemas.dart
void main() {
  for (final MapEntry(key: name, value: text) in generateSchemas().entries) {
    File('schemas/$name.schema.json')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
  }
}

typedef Json = Map<String, Object?>;

/// The text of each schema, by name.
Map<String, String> generateSchemas() => {
  for (final MapEntry(key: name, value: schema) in {
    'settings': _settings,
    'auth': _auth,
    'keybindings': _keybindings,
    'theme': _theme,
    'providers': _providers,
    'mcp': _mcp,
    'extension': _extension,
    'collection': _collection,
  }.entries)
    name:
        '${const JsonEncoder.withIndent('  ').convert({r'$schema': 'http://json-schema.org/draft-07/schema#', r'$id': schemaUrl(name), ...schema})}\n',
};

Json _text(String description) => {'type': 'string', 'description': description};
Json _bool(String description) => {'type': 'boolean', 'description': description};
Json _list(Json items, String description) => {'type': 'array', 'description': description, 'items': items};

/// An object with [properties] and `$schema`. It takes no others, unless [others] says what they are.
Json _object(String description, Json properties, {List<String> required = const [], Object others = false}) => {
  'description': description,
  'type': 'object',
  'properties': {r'$schema': _text('The address of this schema'), ...properties},
  if (required.isNotEmpty) 'required': required,
  'additionalProperties': others,
};

/// The same for an object inside of a file, which has no `$schema`.
Json _part(String description, Json properties, {List<String> required = const [], Object others = false}) {
  final object = _object(description, properties, required: required, others: others);
  return {...object, 'properties': properties};
}

const _anything = <String, Object?>{};
const _values = {
  'type': ['string', 'number', 'boolean'],
};

/// What a value of [option] can be.
Json _option(Option option) => {
  ...switch (option.type) {
    'bool' => {'type': 'boolean'},
    'number' => {'type': 'integer', 'minimum': ?option.min, 'maximum': ?option.max},
    'choice' => {'enum': option.choices},
    'list' => {
      'type': 'array',
      'items': {'type': 'string', 'minLength': 1, if (option.choices.isNotEmpty) 'examples': option.choices},
    },
    'numbers' => {
      'type': 'object',
      'additionalProperties': {'type': 'integer', 'minimum': ?option.min, 'maximum': ?option.max},
    },
    'tools' => {
      'type': 'object',
      'additionalProperties': {'type': 'boolean'},
    },
    'model' => {
      'type': 'string',
      'pattern': '^($lastUsed|[^/]+/.+)\$',
      'examples': [lastUsed, 'claude-code/claude-opus-5-6'],
    },
    'theme' => {'type': 'string', 'examples': builtInThemes.keys.toList()},
    _ => {'type': 'string'},
  },
  'description': [
    option.label,
    if (option.type == 'list') 'The names that are off',
    if (option.type == 'tools') 'Only what differs from the default: true or false for each name',
    ?option.description,
  ].join('. '),
  if (option.type != 'secret') 'default': option.byDefault,
};

final _bundled = [for (final source in ExtensionSource.bundled()) source.manifest].where((m) => !m.hidden).toList();

/// The options of the bundled extensions, by extension: the secret ones, or the others.
Json _optionsOfBundled({required bool secret}) => {
  for (final manifest in _bundled)
    if (manifest.options.where((o) => (o.type == 'secret') == secret).toList() case final options
        when options.isNotEmpty)
      manifest.name: _part('Options of the extension ${manifest.name}', {
        for (final option in options) option.key: _option(option),
      }),
};

final _settings = _object('The settings of den: ~/.den/settings.json. After a change by hand, use /reload.', {
  'options': _part(
    'The options of /settings, by extension. den: those of den itself. Keys and tokens are in auth.json.',
    {
      'den': _part('Options of den', {for (final option in denOptions) option.key: _option(option)}),
      ..._optionsOfBundled(secret: false),
    },
    others: {'type': 'object'},
  ),
  'disabled': _list({
    'type': 'string',
    'examples': [for (final manifest in _bundled) manifest.name],
  }, 'The names of the extensions that are off. /extensions changes it.'),
  'extensions': _list(
    {
      ..._text(
        'A directory: an absolute path, or one that starts with ~/. It loads without a question. '
        'Or a git repository, <repository>@<ref>:<directory>. The ref and the directory are optional; without the '
        'directory, all extensions of a collection load. den update fetches the files.',
      ),
      'pattern': r'^(~[/\\]|/|[A-Za-z]:[/\\]|\\\\|git:|https://|ssh://|file://|[\w.-]+@[\w.-]+:)',
      'examples': ['~/code/my-extension', 'git:github.com/user/repo', 'git:github.com/user/repo@v1:web'],
    },
    'Extensions from git or from a directory. When two have one name, the first one loads. '
    'One in ~/.den/extensions loads without an item here.',
  ),
  'widgets': _list(
    _part(
      'An item of the sidebar',
      {
        'id': {
          ..._text('den/<name>, <extension>/<widget> or status:<id>'),
          'examples': ['den/room', 'den/model', 'status:bash'],
        },
        'visible': _bool('Whether it shows'),
      },
      required: ['id', 'visible'],
    ),
    'The items of the sidebar in their order. /widgets changes it.',
  ),
  'enabled': _list({'type': 'string'}, 'den writes this: extensions that were built in before, and were on'),
  'moved': _bool('den writes this: whether it filled in "enabled"'),
});

final _auth = _object(
  'The keys and tokens of extensions: ~/.den/auth.json, by extension and option. /settings changes it. '
  'Keep this file out of git.',
  _optionsOfBundled(secret: true),
  others: {
    'type': 'object',
    'additionalProperties': {'type': 'string'},
  },
);

/// Names of keys that den takes besides those of [Keymap].
const _otherKeyNames = ['esc', 'return'];

/// A pattern for [text] in upper or lower case. JSON schemas have no flag for that.
String _anyCase(String text) =>
    text.replaceAllMapped(RegExp('[a-z]'), (letter) => '[${letter[0]}${letter[0]!.toUpperCase()}]');

/// In `allOf`, because a `$ref` hides a description beside it.
const _keys = {
  'allOf': [
    {r'$ref': '#/definitions/keys'},
  ],
};

final Json _keybindings = {
  ..._object(
    'The keys of den: ~/.den/keybindings.json, by action or /command. /keys changes it. After a change by hand, use '
    '/reload.',
    {
      for (final action in keyActions)
        action.id: {
          ..._keys,
          'description': action.description,
          'default': action.keys.length == 1 ? action.keys.single : action.keys,
        },
      'app.clipboard.pasteImage': {
        ..._keys,
        'description': 'Put the image on the clipboard into the prompt',
        'default': 'alt+v',
      },
    },
    // Extensions have actions too.
    others: _keys,
  ),
  'definitions': {
    'key': {
      'type': 'string',
      'description': 'Such as ctrl+n, alt+shift+x or f2. A letter needs ctrl, alt or super.',
      'pattern':
          '^((${_anyCase('ctrl|alt|shift|super')})\\+)*'
          '(${_anyCase([...Keymap.keyNames, ..._otherKeyNames].join('|'))}|[!-~])\$',
    },
    'keys': {
      'anyOf': [
        {r'$ref': '#/definitions/key'},
        {
          'type': 'array',
          'description': 'An empty list: no key',
          'items': {r'$ref': '#/definitions/key'},
        },
      ],
    },
  },
};

final _theme = _object('A theme of den: ~/.den/themes/<name>.json. It has only the colors that differ from its base.', {
  'base': {
    'description': 'The built-in theme that gives the other colors',
    'enum': builtInThemes.keys.toList(),
    'default': defaultTheme,
  },
  for (final name in Palette.names)
    name: {'type': 'string', 'description': 'A color, #rrggbb', 'pattern': r'^#[0-9a-fA-F]{6}$'},
});

/// The API of an endpoint, or of its first model.
Json _api(String description) => {
  'description': description,
  'enum': ['openai-completions', 'anthropic-messages'],
};

final _providers = _object(
  'The endpoints of den: ~/.den/providers.json. After a change, use /reload.',
  {
    'providers': {
      'type': 'object',
      'description': 'Each endpoint, by the name that /model shows',
      'additionalProperties': {
        ..._part(
          'An endpoint',
          {
            'api': _api('The format of its API. Default: that of its first model.'),
            'baseUrl': {
              ..._text('The address. With /v1 for openai-completions, without it for anthropic-messages.'),
              'pattern': '^https?://',
            },
            'apiKey': {
              ..._text(
                r'$NAME: an environment variable, also from ~/.den/.env. !command: what it prints. Never the key: '
                'set that in /settings, which wins.',
              ),
              'pattern': r'^(\$[A-Za-z0-9_]+|!.+)$',
            },
            'headers': {
              'type': 'object',
              'description': r'More headers. A value can be $NAME or !command too.',
              'additionalProperties': {'type': 'string'},
            },
            'models': _list(
              _part(
                'A model',
                {
                  'id': _text('The name that the endpoint knows'),
                  'name': _text('The name that /model shows'),
                  'contextWindow': {'type': 'integer', 'minimum': 1, 'description': 'In tokens'},
                  'maxTokens': {'type': 'integer', 'minimum': 1, 'description': 'The longest reply, in tokens'},
                  'reasoning': _bool('Whether it takes a thinking level'),
                  'input': _list({
                    'enum': ['text', 'image'],
                  }, 'What it can read'),
                  'type': _text('classifier: a model that does not chat. den skips it.'),
                },
                required: ['id'],
                others: _anything,
              ),
              'The models. Without it, den asks the endpoint.',
            ),
          },
          required: ['baseUrl'],
          others: _anything,
        ),
        'anyOf': [
          {
            'required': ['api'],
          },
          {
            'required': ['models'],
            'properties': {
              'models': {
                'minItems': 1,
                // A list of schemas is for the items in order, so this is the first model.
                'items': [
                  {
                    'required': ['api'],
                    'properties': {'api': _api('The format of the API of the endpoint')},
                  },
                ],
              },
            },
          },
        ],
      },
    },
  },
  required: ['providers'],
);

final _mcp = _object(
  'The MCP servers of den: ~/.den/mcp.json, in the format that other clients use. After a change, use /reload.',
  {
    'mcpServers': {
      'type': 'object',
      'description': 'Each server by its name: letters, digits, - and _',
      'propertyNames': {'pattern': r'^[A-Za-z0-9_-]+$'},
      'additionalProperties': {
        ..._part('A server: a command to start, or a url', {
          'type': {
            'enum': ['stdio', 'http', 'streamable-http'],
          },
          'command': _text('The program to start; ~/ is the home directory'),
          'args': _list(_values, 'Its arguments'),
          'env': {
            'type': 'object',
            'description': r'Its environment variables. A value can hold ${NAME}, or be !command.',
            'additionalProperties': _values,
          },
          'cwd': _text('Its working directory'),
          'url': _text('The address of an HTTP server'),
          'headers': {
            'type': 'object',
            'description': r'The headers for the url. A value can hold ${NAME}, or be !command.',
            'additionalProperties': _values,
          },
          'enabled': {..._bool('Whether den starts it. /mcp changes it.'), 'default': true},
          'timeout': {'type': 'number', 'description': 'Seconds for one call', 'default': 60},
          'description': _text(
            'What the server offers, in one line. The model reads it to decide when to use the server.',
          ),
          'direct': {
            ..._bool('Whether the model always gets all tools, also with codemode, which else looks them up.'),
            'default': false,
          },
        }, others: _anything),
        'oneOf': [
          {
            'required': ['command'],
          },
          {
            'required': ['url'],
          },
        ],
      },
    },
  },
  others: _anything,
);

/// That the default of an option of one of [types] is a [json] value.
Json _defaultOf(List<String> types, String json) => {
  'if': {
    'properties': {
      'type': {'enum': types},
    },
  },
  'then': {
    'properties': {
      'default': {'type': json},
    },
  },
};

final _extension = _object(
  'The manifest of a den extension: extension.json',
  {
    'name': {..._text('Small letters, digits, - and _'), 'pattern': extensionName.pattern},
    'description': _text('What it does, in one line, for /extensions and /settings'),
    'version': _text('Such as 1.2.0. When it goes up, den shows the new part of CHANGELOG.md.'),
    'capabilities': {
      'type': 'array',
      'description': 'What the extension can do',
      'uniqueItems': true,
      'items': {
        'oneOf': [
          for (final MapEntry(key: name, value: meaning) in capabilityMeaning.entries)
            {'const': name, 'description': meaning},
        ],
      },
    },
    'confinable': _bool('Whether the option "Confine file tools" limits fs to the working directory'),
    'hidden': _bool('Only for extensions that den bundles'),
    'settings': {
      'type': 'object',
      'description': 'The options that /settings shows, by the key for den.setting',
      'additionalProperties': {
        ..._part(
          'An option',
          {
            'type': {
              'enum': Option.types,
              'description':
                  'For several names use list, a checklist whose value is the names that are off. '
                  'For a number for each name use numbers. text is for one value.',
            },
            'label': _text('Its name in /settings'),
            'description': _text('One line about it'),
            'default': {'description': 'Its value until the user changes it. Every type but secret needs one.'},
            'choices': _list({'type': 'string'}, 'What a choice can be, or the names of a list or of numbers'),
            'from': {
              'enum': ['extensions', 'providers'],
              'description': 'For a list or numbers: den gives the names, in place of choices',
            },
            'min': {'type': 'integer', 'description': 'The lowest number'},
            'max': {'type': 'integer', 'description': 'The highest number'},
          },
          required: ['type'],
        ),
        'if': {
          'properties': {
            'type': {'const': 'secret'},
          },
        },
        'else': {
          'required': ['default'],
          'allOf': [
            _defaultOf(['bool'], 'boolean'),
            _defaultOf(['number'], 'integer'),
            _defaultOf(['text', 'choice', 'model', 'theme'], 'string'),
            _defaultOf(['list'], 'array'),
            _defaultOf(['numbers'], 'object'),
          ],
        },
      },
    },
  },
  required: ['name'],
);

final _collection = _object(
  'Several den extensions in one directory: collection.json',
  {
    'extensions': {
      'type': 'array',
      'description': 'The directories of the extensions, beside this file. lib is that of the shared modules.',
      'minItems': 1,
      'uniqueItems': true,
      'items': {
        'type': 'string',
        'pattern': r'^[A-Za-z0-9_][A-Za-z0-9_-]*$',
        'not': {'pattern': '^${_anyCase('lib')}\$'},
      },
    },
  },
  required: ['extensions'],
);
