import 'package:xml/xml.dart';

/// Thrown when an AndroidManifest.xml can't be read or edited.
class ManifestException implements Exception {
  /// Creates an exception with a [message].
  const ManifestException(this.message);

  /// What went wrong.
  final String message;

  @override
  String toString() => 'ManifestException: $message';
}

const String _androidNs = 'http://schemas.android.com/apk/res/android';

XmlDocument _parseManifest(String text, String what) {
  final XmlDocument doc;
  try {
    doc = XmlDocument.parse(text);
  } on XmlException catch (e) {
    throw ManifestException('the $what is not well-formed XML: ${e.message}');
  }
  if (doc.rootElement.name.local != 'manifest') {
    throw ManifestException(
      'the $what root is <${doc.rootElement.name.qualified}>, not <manifest>',
    );
  }
  return doc;
}

String? _androidAttr(XmlElement e, String name) =>
    e.getAttribute(name, namespace: _androidNs) ??
    e.getAttribute('android:$name');

/// Whether [e] (or anything inside it) has an attribute value that refers to
/// a project resource (`@type/name`, `@+id/name` or a theme attribute
/// `?attr/name`, but not the framework's `@android:` nor the `@null` and
/// `@empty` constants) or a manifest placeholder (`${...}`): things only the
/// project's own app has.
bool _refersToProject(XmlElement e) {
  for (final a in e.attributes) {
    final v = a.value;
    if (v.contains(r'${')) return true;
    if (v == '@null' || v == '@empty' || v.startsWith('@android:')) continue;
    if (v.startsWith('@') || v.startsWith('?')) return true;
  }
  return e.childElements.any(_refersToProject);
}

/// The entries of the project [root] a generic shell mirrors, in document
/// order: top-level permissions/features, `<queries>` children and
/// `<application>` `<meta-data>`.
Iterable<XmlElement> _mirrored(XmlElement root) sync* {
  for (final child in root.childElements) {
    final tag = child.name.local;
    if (_namedTopLevel.contains(tag)) {
      yield child;
    } else if (tag == 'queries') {
      yield* child.childElements;
    } else if (tag == 'application') {
      yield* child.childElements.where((m) => m.name.local == 'meta-data');
    }
  }
}

/// The mirrored entries of the project [manifest] that the generic shell
/// can't honor, because they refer to a project resource or a manifest
/// placeholder, each described as `<tag android:name="NAME">` (or `<tag>`
/// without a name), in document order. They are left out of
/// [mergeProjectManifest] and [manifestAdditions].
///
/// Throws [ManifestException] for malformed XML or a non-manifest root.
List<String> projectOnlyManifestEntries(String manifest) {
  final root = _parseManifest(manifest, 'manifest').rootElement;
  return <String>[
    for (final e in _mirrored(root))
      if (_refersToProject(e)) _describe(e),
  ];
}

String _describe(XmlElement e) {
  final name = _androidAttr(e, 'name');
  return name == null
      ? '<${e.name.qualified}>'
      : '<${e.name.qualified} android:name="$name">';
}

/// A canonical, order- and whitespace-independent text for [e]: its name,
/// its attributes sorted, then its child elements, recursively.
String _canonical(XmlElement e) {
  final attributes = e.attributes
      .where((a) => a.name.prefix != 'xmlns' && a.name.qualified != 'xmlns')
      .map((a) => '${a.name.qualified}=${a.value}')
      .toList()
    ..sort();
  final children = e.childElements.map(_canonical).join();
  return '<${e.name.qualified} ${attributes.join(' ')}>$children</>';
}

// Top-level elements a project shell mirrors from the project manifest,
// deduplicated by android:name.
const List<String> _namedTopLevel = <String>[
  'uses-permission',
  'uses-permission-sdk-23',
  'uses-feature',
];

/// A canonical text of the project [manifest] entries a project shell
/// mirrors: `uses-permission(-sdk-23)`, `uses-feature`, `<queries>` children
/// and `<application>` `<meta-data>`. Independent of order, whitespace,
/// comments and duplicates; `''` when there are none. Part of the shell's
/// build key.
///
/// Throws [ManifestException] for malformed XML or a non-manifest root.
String manifestAdditions(String manifest) {
  final root = _parseManifest(manifest, 'manifest').rootElement;
  final entries = <String>{};
  for (final child in root.childElements) {
    final tag = child.name.local;
    if (_namedTopLevel.contains(tag)) {
      if (!_refersToProject(child)) entries.add(_canonical(child));
    } else if (tag == 'queries') {
      for (final q in child.childElements) {
        if (!_refersToProject(q)) entries.add('queries:${_canonical(q)}');
      }
    } else if (tag == 'application') {
      for (final m in child.childElements) {
        if (m.name.local == 'meta-data' && !_refersToProject(m)) {
          entries.add('application:${_canonical(m)}');
        }
      }
    }
  }
  return (entries.toList()..sort()).join('\n');
}

/// The shell's [shellManifest] with the project's mirrored entries added
/// (except the [projectOnlyManifestEntries], which the shell can't honor):
/// missing `uses-permission(-sdk-23)`/`uses-feature` (by android:name),
/// `<application>` `<meta-data>` (by android:name; the shell's own win) and
/// `<queries>` children (merged into the shell's single `<queries>`, without
/// duplicates). Everything else of the shell stays as it is; with nothing to
/// add the text comes back byte-identical. Idempotent.
///
/// Throws [ManifestException] if either manifest is malformed.
String mergeProjectManifest({
  required String shellManifest,
  required String projectManifest,
}) {
  final shellDoc = _parseManifest(shellManifest, 'shell manifest');
  final projectDoc = _parseManifest(projectManifest, 'project manifest');
  final shell = shellDoc.rootElement;
  final project = projectDoc.rootElement;

  final topLevel = <XmlElement>[];
  final metaData = <XmlElement>[];
  final queries = <XmlElement>[];

  // Permissions and features: key by tag + android:name (or canonical form
  // for nameless entries such as glEsVersion features).
  String key(XmlElement e) =>
      '${e.name.local}|${_androidAttr(e, 'name') ?? _canonical(e)}';
  final have = <String>{
    for (final e in shell.childElements)
      if (_namedTopLevel.contains(e.name.local)) key(e),
  };
  for (final e in project.childElements) {
    if (_namedTopLevel.contains(e.name.local) &&
        !_refersToProject(e) &&
        have.add(key(e))) {
      topLevel.add(e);
    }
  }

  final shellApp = _firstChild(shell, 'application');
  final haveMeta = <String>{
    if (shellApp != null)
      for (final m in shellApp.childElements)
        if (m.name.local == 'meta-data') _androidAttr(m, 'name') ?? '',
  };
  for (final app in project.childElements) {
    if (app.name.local != 'application') continue;
    for (final m in app.childElements) {
      if (m.name.local == 'meta-data' &&
          !_refersToProject(m) &&
          haveMeta.add(_androidAttr(m, 'name') ?? _canonical(m))) {
        metaData.add(m);
      }
    }
  }

  final shellQueries = _firstChild(shell, 'queries');
  final haveQueries = <String>{
    if (shellQueries != null)
      for (final q in shellQueries.childElements) _canonical(q),
  };
  for (final q in project.childElements) {
    if (q.name.local != 'queries') continue;
    for (final child in q.childElements) {
      if (!_refersToProject(child) && haveQueries.add(_canonical(child))) {
        queries.add(child);
      }
    }
  }

  if (topLevel.isEmpty && metaData.isEmpty && queries.isEmpty) {
    return shellManifest;
  }

  XmlElement copy(XmlElement e) => _withNamespaces(e.copy(), shell, project);

  if (topLevel.isNotEmpty) {
    // Before <application>, after any existing permissions.
    final anchor = shellApp ?? _lastElement(shell);
    _insertBefore(shell, anchor, topLevel.map(copy).toList(), '    ');
  }
  if (metaData.isNotEmpty) {
    final app = shellApp ??
        _appendChild(shell, XmlElement(XmlName('application')), '    ');
    _appendChildren(app, metaData.map(copy).toList(), '        ', '    ');
  }
  if (queries.isNotEmpty) {
    final target = shellQueries ??
        _appendChild(shell, XmlElement(XmlName('queries')), '    ');
    _appendChildren(target, queries.map(copy).toList(), '        ', '    ');
  }
  return shellDoc.toXmlString();
}

XmlElement? _firstChild(XmlElement parent, String local) {
  for (final e in parent.childElements) {
    if (e.name.local == local) return e;
  }
  return null;
}

XmlElement? _lastElement(XmlElement parent) {
  XmlElement? last;
  for (final e in parent.childElements) {
    last = e;
  }
  return last;
}

/// Declares on [e] any namespace prefix it (or its subtree) uses that
/// [shell] doesn't declare, with the URI [project] gives it, so the copy
/// stays well-formed.
XmlElement _withNamespaces(XmlElement e, XmlElement shell, XmlElement project) {
  final prefixes = <String>{};
  void collect(XmlElement node) {
    final prefix = node.name.prefix;
    if (prefix != null) prefixes.add(prefix);
    for (final a in node.attributes) {
      final p = a.name.prefix;
      if (p != null && p != 'xmlns') prefixes.add(p);
    }
    node.childElements.forEach(collect);
  }

  collect(e);
  for (final prefix in prefixes) {
    if (prefix == 'xml') continue;
    if (shell.getAttribute('xmlns:$prefix') != null) continue;
    if (e.getAttribute('xmlns:$prefix') != null) continue;
    final uri = project.getAttribute('xmlns:$prefix');
    if (uri != null) {
      e.attributes.add(XmlAttribute(XmlName(prefix, 'xmlns'), uri));
    }
  }
  return e;
}

void _insertBefore(
  XmlElement parent,
  XmlElement? anchor,
  List<XmlElement> elements,
  String indent,
) {
  final nodes = <XmlNode>[
    for (final e in elements) ...<XmlNode>[e, XmlText('\n$indent')],
  ];
  if (anchor == null) {
    parent.children.addAll(nodes);
    return;
  }
  parent.children.insertAll(parent.children.indexOf(anchor), nodes);
}

/// Appends [elements] to [parent], each on its own line at [indent], keeping
/// the closing tag at [closeIndent].
void _appendChildren(
  XmlElement parent,
  List<XmlElement> elements,
  String indent,
  String closeIndent,
) {
  final children = parent.children;
  // Drop trailing whitespace before the closing tag; it is re-added.
  while (children.isNotEmpty &&
      children.last is XmlText &&
      children.last.value!.trim().isEmpty) {
    children.removeLast();
  }
  for (final e in elements) {
    children
      ..add(XmlText('\n$indent'))
      ..add(e);
  }
  children.add(XmlText('\n$closeIndent'));
}

XmlElement _appendChild(XmlElement parent, XmlElement child, String indent) {
  _appendChildren(parent, <XmlElement>[child], indent, '');
  return child;
}

const String _providerName = 'dev.perch.loader.PerchProvider';
const String _provider = '<provider android:name="$_providerName" '
    'android:authorities="\${applicationId}.perch" '
    'android:exported="false" android:initOrder="1000"/>';

const String _connectActivityName = 'dev.perch.loader.PerchConnectActivity';

const String _connectActivity =
    '<activity android:name="$_connectActivityName" '
    'android:exported="true" android:excludeFromRecents="true" '
    'android:noHistory="true" '
    'android:theme="@android:style/Theme.Translucent.NoTitleBar">\n'
    '            <intent-filter>\n'
    '                <action android:name="android.intent.action.VIEW"/>\n'
    '                <category android:name="android.intent.category.DEFAULT"/>\n'
    '                <category android:name="android.intent.category.BROWSABLE"/>\n'
    '                <data android:scheme="perch" android:host="connect"/>\n'
    '            </intent-filter>\n'
    '        </activity>';

const List<String> _wifiPermissions = <String>[
  'android.permission.INTERNET',
  'android.permission.ACCESS_NETWORK_STATE',
];

/// [manifest] (a debug manifest [addLoaderProvider] already edited) with what
/// the Wi-Fi loader needs: the INTERNET and ACCESS_NETWORK_STATE permissions
/// (unless already declared; one in a comment is not) and the exported
/// `PerchConnectActivity`, which opens `perch://connect` links, in its
/// `<application>`. Textual, like [addLoaderProvider]; idempotent.
///
/// Throws [ManifestException] for malformed XML or a manifest without an
/// open `<application>`.
String addWifiLoaderEntries(String manifest) {
  final doc = _parseManifest(manifest, 'debug manifest');
  final declared = doc
      .findAllElements('uses-permission')
      .map((p) => _androidAttr(p, 'name'))
      .toSet();
  final hasActivity = doc
      .findAllElements('activity')
      .any((a) => _androidAttr(a, 'name') == _connectActivityName);
  final missing = _wifiPermissions.where((p) => !declared.contains(p));
  if (hasActivity && missing.isEmpty) return manifest;

  // Comments blanked (same length): tags inside them are never matched.
  String masked(String text) => text.replaceAllMapped(
        RegExp(r'<!--[\s\S]*?-->'),
        (m) => m[0]!.replaceAll(RegExp(r'[^\n]'), ' '),
      );

  var out = manifest;
  if (!hasActivity) {
    final close = masked(out).indexOf('</application>');
    if (close == -1) {
      throw const ManifestException(
        'the debug manifest has no <application> for the connect activity',
      );
    }
    out = out.replaceRange(close, close, '    $_connectActivity\n    ');
  }
  if (missing.isNotEmpty) {
    final open = RegExp(r'''<manifest\b(?:[^>"']|"[^"]*"|'[^']*')*>''')
        .firstMatch(masked(out));
    if (open == null) {
      throw const ManifestException('the debug manifest has no <manifest>');
    }
    final lines =
        missing.map((p) => '\n    <uses-permission android:name="$p"/>').join();
    out = out.replaceRange(open.end, open.end, lines);
  }
  _parseManifest(out, 'edited debug manifest'); // still well-formed
  return out;
}

/// [manifest] (an `src/debug/AndroidManifest.xml`, or null when there is
/// none) with the Perch loader's `<provider>` in its `<application>`.
///
/// The edit is textual, so comments and formatting survive: the provider
/// goes into the first real (not commented-out) `<application>`, expanding
/// a self-closing one, or a new `<application>` before `</manifest>`. A
/// manifest that already has the provider comes back unchanged.
///
/// Throws [ManifestException] for malformed XML or a non-manifest root.
String addLoaderProvider(String? manifest) {
  if (manifest == null) {
    return '<manifest xmlns:android="$_androidNs">\n'
        '    <application>\n'
        '        $_provider\n'
        '    </application>\n'
        '</manifest>\n';
  }
  final doc = _parseManifest(manifest, 'debug manifest');
  final hasProvider = doc.findAllElements('provider').any(
        (p) => _androidAttr(p, 'name') == _providerName,
      );
  if (hasProvider) return manifest;

  // Blank out comments (same length) so tags inside them are never matched.
  final masked = manifest.replaceAllMapped(
    RegExp(r'<!--[\s\S]*?-->'),
    (m) => m[0]!.replaceAll(RegExp(r'[^\n]'), ' '),
  );
  final application = RegExp(
    r'''<application\b(?:[^>"']|"[^"]*"|'[^']*')*?(/?)>''',
  ).firstMatch(masked);

  String out;
  if (application != null && application[1] == '/') {
    // <application ... /> : open it, add the provider, close it.
    final tag = manifest.substring(application.start, application.end);
    final open = tag.replaceFirst(RegExp(r'\s*/>$'), '>');
    out = manifest.replaceRange(
      application.start,
      application.end,
      '$open\n        $_provider\n    </application>',
    );
  } else if (application != null) {
    out = manifest.replaceRange(
      application.end,
      application.end,
      '\n        $_provider',
    );
  } else {
    final close = masked.lastIndexOf('</manifest>');
    if (close == -1) {
      throw const ManifestException('the debug manifest has no </manifest>');
    }
    out = manifest.replaceRange(
      close,
      close,
      '    <application>\n        $_provider\n    </application>\n',
    );
  }
  _parseManifest(out, 'edited debug manifest'); // sanity: still well-formed
  return out;
}
