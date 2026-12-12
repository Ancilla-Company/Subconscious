import 'package:core_business_logic/core_business_logic.dart';

/// The `android` client tool group (contract: `.agents/tasks/desktop-automation/
/// contracts.md`, section 3). The engine shows the tools to the model as
/// `android__<id>`.
abstract final class AndroidToolDefinitions {
  static const String group = 'android';
  static const String title = 'Android device';

  /// The timeout the engine waits for an action, in seconds.
  static const int actionTimeoutSeconds = 30;

  /// `request_control` waits for a person, so it gets longer.
  static const int requestControlTimeoutSeconds = 60;

  /// How long the consent dialog stays open before it counts as a "no". Kept
  /// under [requestControlTimeoutSeconds] so the answer reaches the engine.
  static const int consentTimeoutSeconds = 55;

  static const List<String> keys = <String>[
    'back',
    'home',
    'recents',
    'notifications',
    'quick_settings',
    'power_dialog',
    'lock_screen',
  ];

  static const List<String> observeModes = <String>[
    'none',
    'tree',
    'screenshot',
    'both',
  ];

  /// The group with every tool.
  static ClientToolGroup get all => ClientToolGroup(
    group: group,
    title: title,
    tools: tools,
  );

  /// The group with no tools: registering it removes the group on the engine.
  static const ClientToolGroup none = ClientToolGroup(
    group: group,
    title: title,
    tools: <ClientToolDefinition>[],
  );

  static Map<String, dynamic> _observe() => <String, dynamic>{
    'type': 'string',
    'enum': observeModes,
    'default': 'tree',
    'description':
        'What to return after the action: the screen tree (default), a '
        'screenshot, both, or nothing.',
  };

  static Map<String, dynamic> _object(
    Map<String, dynamic> properties, [
    List<String> required = const <String>[],
  ]) => <String, dynamic>{
    'type': 'object',
    'properties': properties,
    if (required.isNotEmpty) 'required': required,
  };

  static Map<String, dynamic> _target(String verb) => <String, dynamic>{
    'ref': <String, dynamic>{
      'type': 'string',
      'description':
          'The ref of the element to $verb, from the latest observation '
          '(preferred). Refs are only valid until the next observation.',
    },
    'x': <String, dynamic>{
      'type': 'number',
      'description': 'Screen x in pixels, when there is no ref.',
    },
    'y': <String, dynamic>{
      'type': 'number',
      'description': 'Screen y in pixels, when there is no ref.',
    },
    'observe': _observe(),
  };

  static List<ClientToolDefinition> get tools => <ClientToolDefinition>[
    ClientToolDefinition(
      id: 'request_control',
      description:
          'Ask the user for permission to control this Android phone. A '
          'consent dialog appears on the device with your reason, a time '
          'limit and an action budget. Call this first: every other tool '
          'except capabilities fails with no_control_session until the user '
          'allows it. Returns {ok, granted}. Say plainly what you want to do.',
      inputSchema: _object(<String, dynamic>{
        'reason': <String, dynamic>{
          'type': 'string',
          'description': 'Why you need control, shown to the user.',
        },
        'minutes': <String, dynamic>{
          'type': 'integer',
          'minimum': 1,
          'maximum': 60,
          'default': 15,
          'description': 'How long the session may last.',
        },
        'max_actions': <String, dynamic>{
          'type': 'integer',
          'minimum': 1,
          'maximum': 1000,
          'default': 200,
          'description':
              'How many actions (tap, type, swipe, ...) the session allows.',
        },
      }, <String>['reason']),
      operation: 'execute',
      timeoutSeconds: requestControlTimeoutSeconds,
    ),
    const ClientToolDefinition(
      id: 'capabilities',
      description:
          'What this Android version can do (screenshots, window '
          'screenshots, gestures, system keys), the screen size and the '
          'state of the control session. Needs no control session.',
      inputSchema: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{},
      },
      operation: 'read',
      readOnly: true,
      timeoutSeconds: actionTimeoutSeconds,
    ),
    ClientToolDefinition(
      id: 'get_screen',
      description:
          'Read the screen as a tree of nodes: ref, role, text, description, '
          'id, bounds and flags (clickable, editable, scrollable, focused, '
          'disabled, password, sensitive, ...). Text in password fields and '
          'in nodes the app marks as sensitive is hidden. Refs are valid '
          'until the next observation.',
      inputSchema: _object(<String, dynamic>{
        'max_nodes': <String, dynamic>{
          'type': 'integer',
          'default': 400,
          'description': 'Stop after this many nodes.',
        },
        'include_offscreen': <String, dynamic>{
          'type': 'boolean',
          'default': false,
          'description': 'Also list nodes that are scrolled out of view.',
        },
      }),
      operation: 'read',
      readOnly: true,
      timeoutSeconds: actionTimeoutSeconds,
    ),
    ClientToolDefinition(
      id: 'screenshot',
      description:
          'Take a screenshot (returned as an image when the model can see '
          'images). Protected windows fail with secure_window. Window '
          'screenshots need Android 14.',
      inputSchema: _object(<String, dynamic>{
        'target': <String, dynamic>{
          'type': 'string',
          'enum': <String>['display', 'window'],
          'default': 'display',
        },
        'window_id': <String, dynamic>{
          'type': 'integer',
          'description':
              'The window id from get_screen (target window; default the '
              'active window).',
        },
        'max_edge': <String, dynamic>{
          'type': 'integer',
          'default': 1568,
          'description': 'Longest edge of the image in pixels.',
        },
      }),
      operation: 'read',
      readOnly: true,
      timeoutSeconds: actionTimeoutSeconds,
    ),
    ClientToolDefinition(
      id: 'tap',
      description:
          'Tap an element (by ref) or a point (x, y). Uses the element\'s '
          'click action when it has one, otherwise a touch gesture.',
      inputSchema: _object(_target('tap')),
      operation: 'execute',
      timeoutSeconds: actionTimeoutSeconds,
    ),
    ClientToolDefinition(
      id: 'long_press',
      description: 'Press and hold an element (by ref) or a point (x, y).',
      inputSchema: _object(<String, dynamic>{
        ..._target('press'),
        'duration_ms': <String, dynamic>{
          'type': 'integer',
          'default': 600,
          'description': 'How long to hold.',
        },
      }),
      operation: 'execute',
      timeoutSeconds: actionTimeoutSeconds,
    ),
    ClientToolDefinition(
      id: 'swipe',
      description: 'Swipe from one screen point to another.',
      inputSchema: _object(<String, dynamic>{
        'x1': <String, dynamic>{'type': 'number'},
        'y1': <String, dynamic>{'type': 'number'},
        'x2': <String, dynamic>{'type': 'number'},
        'y2': <String, dynamic>{'type': 'number'},
        'duration_ms': <String, dynamic>{'type': 'integer', 'default': 300},
        'observe': _observe(),
      }, <String>['x1', 'y1', 'x2', 'y2']),
      operation: 'execute',
      timeoutSeconds: actionTimeoutSeconds,
    ),
    ClientToolDefinition(
      id: 'scroll',
      description:
          'Scroll a list or page. "down" shows what is below. Without a ref '
          'the largest scrollable area on screen is used.',
      inputSchema: _object(<String, dynamic>{
        'ref': <String, dynamic>{
          'type': 'string',
          'description': 'The scrollable element (optional).',
        },
        'direction': <String, dynamic>{
          'type': 'string',
          'enum': <String>['up', 'down', 'left', 'right'],
        },
        'observe': _observe(),
      }, <String>['direction']),
      operation: 'execute',
      timeoutSeconds: actionTimeoutSeconds,
    ),
    ClientToolDefinition(
      id: 'type',
      description:
          'Type text into a text field: the one given by ref, or the field '
          'that has the focus. By default the text replaces what is there. '
          'With submit the Enter key is pressed afterwards (Android 11+).',
      inputSchema: _object(<String, dynamic>{
        'text': <String, dynamic>{'type': 'string'},
        'ref': <String, dynamic>{
          'type': 'string',
          'description': 'The text field (optional; default the focused one).',
        },
        'replace': <String, dynamic>{
          'type': 'boolean',
          'default': true,
          'description': 'Replace the current text instead of inserting.',
        },
        'submit': <String, dynamic>{
          'type': 'boolean',
          'default': false,
          'description': 'Press Enter after typing.',
        },
        'observe': _observe(),
      }, <String>['text']),
      operation: 'execute',
      timeoutSeconds: actionTimeoutSeconds,
    ),
    ClientToolDefinition(
      id: 'key',
      description:
          'Press a system key: back, home, recents, notifications, '
          'quick_settings, power_dialog or lock_screen (Android 9+).',
      inputSchema: _object(<String, dynamic>{
        'key': <String, dynamic>{'type': 'string', 'enum': keys},
        'observe': _observe(),
      }, <String>['key']),
      operation: 'execute',
      timeoutSeconds: actionTimeoutSeconds,
    ),
    ClientToolDefinition(
      id: 'launch_app',
      description:
          'Open an app by package name or by the name under its launcher '
          'icon. Fails with launch_blocked when Android does not bring it '
          'to the front.',
      inputSchema: _object(<String, dynamic>{
        'package': <String, dynamic>{
          'type': 'string',
          'description': 'The application id, e.g. com.android.settings.',
        },
        'name': <String, dynamic>{
          'type': 'string',
          'description': 'The app\'s name, e.g. "Settings".',
        },
        'observe': _observe(),
      }),
      operation: 'execute',
      timeoutSeconds: actionTimeoutSeconds,
    ),
    ClientToolDefinition(
      id: 'wait',
      description:
          'Wait for the screen to change. With until_text, return as soon '
          'as that text is on screen (or when the time is up; matched tells '
          'which).',
      inputSchema: _object(<String, dynamic>{
        'ms': <String, dynamic>{
          'type': 'integer',
          'minimum': 0,
          'maximum': 10000,
          'default': 500,
        },
        'until_text': <String, dynamic>{
          'type': 'string',
          'description': 'Text to wait for (case-insensitive).',
        },
        'observe': _observe(),
      }),
      operation: 'execute',
      timeoutSeconds: actionTimeoutSeconds,
    ),
  ];
}
