import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';
import 'package:xml/xml.dart';

String fixture(String relative) =>
    File('test/fixtures/$relative').readAsStringSync();

String get shellManifest => fixture('manifests/shell.AndroidManifest.xml');
String get helloManifest => fixture('manifests/hello.AndroidManifest.xml');

const String androidNs = 'http://schemas.android.com/apk/res/android';

XmlDocument parse(String text) => XmlDocument.parse(text);

String? attr(XmlElement e, String name) =>
    e.getAttribute(name, namespace: androidNs);

List<String?> names(XmlDocument doc, String element) => doc
    .findAllElements(element)
    .where((e) => e.parentElement?.name.local == 'manifest')
    .map((e) => attr(e, 'name'))
    .toList();

Iterable<XmlElement> applicationMetaData(XmlDocument doc) => doc
    .findAllElements('application')
    .expand((a) => a.childElements)
    .where((e) => e.name.local == 'meta-data');

String projectManifest(String body, {String extraNs = ''}) =>
    '<manifest xmlns:android="$androidNs"$extraNs>\n$body</manifest>\n';

const String permInternet =
    '    <uses-permission android:name="android.permission.INTERNET"/>\n';
const String permCamera =
    '    <uses-permission android:name="android.permission.CAMERA"/>\n';

void main() {
  group('manifestAdditions', () {
    test('a stock manifest has additions (its queries and meta-data)', () {
      expect(manifestAdditions(shellManifest), isNotEmpty);
    });

    test('a manifest with none of the mirrored elements is empty', () {
      const text = '<manifest xmlns:android="$androidNs">\n'
          '  <application android:label="x">\n'
          '    <activity android:name=".MainActivity"/>\n'
          '  </application>\n'
          '</manifest>\n';
      expect(manifestAdditions(text), '');
    });

    test('adding a permission changes the additions', () {
      final base = projectManifest(permInternet);
      final more = projectManifest(permInternet + permCamera);
      expect(manifestAdditions(more), isNot(manifestAdditions(base)));
      expect(manifestAdditions(base), isNotEmpty);
    });

    test('is independent of element order, whitespace and comments', () {
      final a = projectManifest(permInternet + permCamera);
      final b = projectManifest(
        '<!-- comment -->\n'
        '<uses-permission   android:name="android.permission.CAMERA" />\n'
        '<uses-permission android:name="android.permission.INTERNET"/>\n',
      );
      expect(manifestAdditions(a), manifestAdditions(b));
    });

    test('duplicates count once', () {
      final once = projectManifest(permInternet);
      final twice = projectManifest(permInternet + permInternet);
      expect(manifestAdditions(twice), manifestAdditions(once));
    });

    test('other elements (activities, application attributes) are ignored', () {
      final plain = projectManifest(permInternet);
      final busy = projectManifest(
        '$permInternet'
        '    <application android:label="Different" android:name=".App">\n'
        '      <activity android:name=".Other"/>\n'
        '      <service android:name=".Svc"/>\n'
        '    </application>\n',
      );
      expect(manifestAdditions(busy), manifestAdditions(plain));
    });

    test('application meta-data and queries are part of it', () {
      final base = projectManifest(permInternet);
      final withMeta = projectManifest(
        '$permInternet'
        '    <application>\n'
        '      <meta-data android:name="k" android:value="v"/>\n'
        '    </application>\n',
      );
      final withQueries = projectManifest(
        '$permInternet'
        '    <queries><package android:name="com.example"/></queries>\n',
      );
      expect(manifestAdditions(withMeta), isNot(manifestAdditions(base)));
      expect(manifestAdditions(withQueries), isNot(manifestAdditions(base)));
    });

    test('malformed XML throws ManifestException', () {
      expect(
        () => manifestAdditions('<manifest><uses-permission'),
        throwsA(isA<ManifestException>()),
      );
      expect(() => manifestAdditions(''), throwsA(isA<ManifestException>()));
      expect(
        () => manifestAdditions('<notmanifest/>'),
        throwsA(isA<ManifestException>()),
      );
    });
  });

  group('mergeProjectManifest', () {
    String merge(String project) => mergeProjectManifest(
          shellManifest: shellManifest,
          projectManifest: project,
        );

    test('nothing to add: the shell manifest comes back byte-identical', () {
      const plain = '<manifest xmlns:android="$androidNs">\n'
          '  <application android:label="x"/>\n'
          '</manifest>\n';
      expect(merge(plain), shellManifest);
    });

    test('the hello project (url_launcher queries) adds its extra query', () {
      final out = parse(merge(helloManifest));
      final queries = out.findAllElements('queries').toList();
      expect(queries, hasLength(1), reason: 'one merged <queries>');
      final intents = queries.single.findElements('intent').toList();
      expect(intents, hasLength(2));
      final actions = intents
          .map((i) => attr(i.findElements('action').single, 'name'))
          .toList();
      expect(actions, <String?>[
        'android.intent.action.PROCESS_TEXT',
        'android.intent.action.VIEW',
      ]);
    });

    test('permissions are unioned and never duplicated', () {
      final project = projectManifest(permInternet + permCamera);
      final out = parse(merge(project));
      expect(
        names(out, 'uses-permission'),
        <String?>[
          'android.permission.INTERNET',
          'android.permission.CAMERA',
        ],
      );
      // Merging the same project again adds nothing.
      final again = parse(
        mergeProjectManifest(
          shellManifest: out.toXmlString(),
          projectManifest: project,
        ),
      );
      expect(names(again, 'uses-permission'), hasLength(2));
    });

    test('uses-feature entries are added and deduplicated by name', () {
      final project = projectManifest(
        '    <uses-feature android:name="android.hardware.camera" '
        'android:required="false"/>\n'
        '    <uses-feature android:name="android.hardware.camera" '
        'android:required="true"/>\n'
        '    <uses-feature android:name="android.hardware.location.gps"/>\n',
      );
      final out = parse(merge(project));
      expect(names(out, 'uses-feature'), <String?>[
        'android.hardware.camera',
        'android.hardware.location.gps',
      ]);
    });

    test('application meta-data is added; the shell keeps its own', () {
      final project = projectManifest(
        '    <application>\n'
        '      <meta-data android:name="com.google.android.geo.API_KEY" '
        'android:value="KEY"/>\n'
        '      <meta-data android:name="flutterEmbedding" '
        'android:value="1"/>\n'
        '    </application>\n',
      );
      final out = parse(merge(project));
      final meta = <String?, String?>{
        for (final m in applicationMetaData(out))
          attr(m, 'name'): attr(m, 'value'),
      };
      expect(meta['com.google.android.geo.API_KEY'], 'KEY');
      expect(meta['flutterEmbedding'], '2', reason: 'the shell wins');
      expect(
        applicationMetaData(out).where(
          (m) => attr(m, 'name') == 'flutterEmbedding',
        ),
        hasLength(1),
      );
    });

    test('queries from several sources merge into one element, no duplicates',
        () {
      final project = projectManifest(
        '    <queries>\n'
        '      <package android:name="com.example.one"/>\n'
        '      <intent><action android:name="android.intent.action.PROCESS_TEXT"/>'
        '<data android:mimeType="text/plain"/></intent>\n'
        '    </queries>\n'
        '    <queries>\n'
        '      <package android:name="com.example.two"/>\n'
        '    </queries>\n',
      );
      final out = parse(merge(project));
      final queries = out.findAllElements('queries').toList();
      expect(queries, hasLength(1));
      final packages = queries.single
          .findElements('package')
          .map((p) => attr(p, 'name'))
          .toList();
      expect(packages, <String?>['com.example.one', 'com.example.two']);
      expect(queries.single.findElements('intent'), hasLength(1),
          reason: 'the PROCESS_TEXT intent the shell already has');
    });

    test('the shell\'s own application, activities and attributes survive', () {
      final project = projectManifest(
        '$permCamera'
        '    <application android:label="Project" android:name=".App">\n'
        '      <activity android:name=".Other"/>\n'
        '      <service android:name=".Svc"/>\n'
        '    </application>\n',
      );
      final out = parse(merge(project));
      final app = out.findAllElements('application').single;
      expect(attr(app, 'label'), 'Perch');
      expect(attr(app, 'name'), r'${applicationName}');
      expect(
        app.findElements('activity').map((a) => attr(a, 'name')).toList(),
        <String?>['.MainActivity'],
      );
      expect(app.findElements('service'), isEmpty);
    });

    test('is idempotent', () {
      final once = merge(helloManifest);
      final twice = mergeProjectManifest(
        shellManifest: once,
        projectManifest: helloManifest,
      );
      expect(twice, once);
    });

    test('the merge result is well-formed XML with the android namespace', () {
      final out = parse(merge(helloManifest));
      expect(out.rootElement.name.local, 'manifest');
      expect(
        out.rootElement.getAttribute('xmlns:android'),
        androidNs,
      );
    });

    test('a project namespace prefix (tools:) stays well-formed', () {
      final project = projectManifest(
        '    <uses-permission android:name="android.permission.CAMERA" '
        'tools:targetApi="31"/>\n',
        extraNs: ' xmlns:tools="http://schemas.android.com/tools"',
      );
      final merged = merge(project);
      final out = parse(merged);
      expect(
          names(out, 'uses-permission'), contains('android.permission.CAMERA'));
      expect(merged, contains('xmlns:tools'));
    });

    test('merged additions agree with manifestAdditions', () {
      final merged = merge(helloManifest);
      // The additions of the merged manifest cover the project's.
      expect(manifestAdditions(merged), isNotEmpty);
      expect(
        mergeProjectManifest(
          shellManifest: merged,
          projectManifest: helloManifest,
        ),
        merged,
      );
    });

    test('a malformed project manifest throws ManifestException', () {
      for (final bad in <String>['', 'not xml', '<manifest>', '<other/>']) {
        expect(
          () => merge(bad),
          throwsA(isA<ManifestException>()),
          reason: '"$bad"',
        );
      }
    });

    test('a malformed shell manifest throws ManifestException', () {
      expect(
        () => mergeProjectManifest(
          shellManifest: '<manifest',
          projectManifest: helloManifest,
        ),
        throwsA(isA<ManifestException>()),
      );
    });
  });

  group('addLoaderProvider', () {
    const providerName = 'dev.perch.loader.PerchProvider';

    XmlElement provider(XmlDocument doc) => doc
        .findAllElements('provider')
        .singleWhere((p) => attr(p, 'name') == providerName);

    void expectProvider(String manifest) {
      final doc = parse(manifest);
      final p = provider(doc);
      expect(attr(p, 'authorities'), r'${applicationId}.perch');
      expect(attr(p, 'exported'), 'false');
      expect(attr(p, 'initOrder'), '1000');
      expect(p.parentElement!.name.local, 'application');
      expect(p.parentElement!.parentElement!.name.local, 'manifest');
      expect(
        doc.findAllElements('provider').where(
              (e) => attr(e, 'name') == providerName,
            ),
        hasLength(1),
      );
    }

    test('no manifest at all: a minimal one is created', () {
      final out = addLoaderProvider(null);
      expectProvider(out);
      expect(parse(out).rootElement.getAttribute('xmlns:android'), androidNs);
    });

    test('the real debug template (permission, no application)', () {
      for (final sdk in <String>['3.10.6', '3.29.3', '3.50.0']) {
        final text = fixture('templates/$sdk/debug.AndroidManifest.xml.tmpl');
        final out = addLoaderProvider(text);
        expectProvider(out);
        final doc = parse(out);
        expect(names(doc, 'uses-permission'),
            <String?>['android.permission.INTERNET'],
            reason: sdk);
        expect(out, contains('The INTERNET permission is required'),
            reason: 'the comment survives');
      }
    });

    test('an existing <application> gets the provider and keeps its content',
        () {
      const text = '<manifest xmlns:android="$androidNs"\n'
          '    xmlns:tools="http://schemas.android.com/tools">\n'
          '  <application android:label="Debug" tools:replace="android:label">\n'
          '    <activity android:name=".DebugActivity"/>\n'
          '  </application>\n'
          '</manifest>\n';
      final out = addLoaderProvider(text);
      expectProvider(out);
      final app = parse(out).findAllElements('application').single;
      expect(attr(app, 'label'), 'Debug');
      expect(app.getAttribute('tools:replace'), 'android:label');
      expect(
        app.findElements('activity').map((a) => attr(a, 'name')).toList(),
        <String?>['.DebugActivity'],
      );
    });

    test('a self-closing <application/> is expanded, attributes kept', () {
      const text = '<manifest xmlns:android="$androidNs">\n'
          '  <application android:label="Debug" android:name=".App"/>\n'
          '</manifest>\n';
      final out = addLoaderProvider(text);
      expectProvider(out);
      final app = parse(out).findAllElements('application').single;
      expect(attr(app, 'label'), 'Debug');
      expect(attr(app, 'name'), '.App');
    });

    test('a self-closing <application /> with extra spaces', () {
      const text = '<manifest xmlns:android="$androidNs">\n'
          '  <application   android:label="Debug"   />\n'
          '</manifest>\n';
      expectProvider(addLoaderProvider(text));
    });

    test('a commented-out <application> is not used as the target', () {
      const text = '<manifest xmlns:android="$androidNs">\n'
          '  <!-- <application android:label="old"> -->\n'
          '  <uses-permission android:name="android.permission.INTERNET"/>\n'
          '</manifest>\n';
      final out = addLoaderProvider(text);
      expectProvider(out);
      expect(out, contains('<!-- <application android:label="old"> -->'));
      expect(parse(out).findAllElements('application'), hasLength(1));
    });

    test('a comment with <application> before the real one is skipped', () {
      const text = '<manifest xmlns:android="$androidNs">\n'
          '  <!-- <application android:label="decoy"> -->\n'
          '  <application android:label="real">\n'
          '    <activity android:name=".A"/>\n'
          '  </application>\n'
          '</manifest>\n';
      final out = addLoaderProvider(text);
      expectProvider(out);
      expect(out, contains('<!-- <application android:label="decoy"> -->'));
      final app = parse(out).findAllElements('application').single;
      expect(attr(app, 'label'), 'real');
    });

    test('a comment containing </manifest> does not fool the closing tag', () {
      const text = '<manifest xmlns:android="$androidNs">\n'
          '  <!-- </manifest> -->\n'
          '</manifest>\n';
      final out = addLoaderProvider(text);
      expectProvider(out);
      expect(out, contains('<!-- </manifest> -->'));
    });

    test('a multi-line <application> start tag works', () {
      const text = '<manifest xmlns:android="$androidNs">\n'
          '  <application\n'
          '      android:label="Debug"\n'
          '      android:name=".App">\n'
          '  </application>\n'
          '</manifest>\n';
      expectProvider(addLoaderProvider(text));
    });

    test('a provider already present: the text is returned unchanged', () {
      final once = addLoaderProvider(null);
      expect(addLoaderProvider(once), once);
    });

    test('is idempotent on every shape', () {
      for (final text in <String?>[
        null,
        fixture('templates/3.50.0/debug.AndroidManifest.xml.tmpl'),
        '<manifest xmlns:android="$androidNs"><application/></manifest>',
      ]) {
        final once = addLoaderProvider(text);
        expect(addLoaderProvider(once), once);
      }
    });

    for (final bad in <String>[
      '',
      'not xml',
      '<manifest xmlns:android="$androidNs">',
      '<manifest xmlns:android="$androidNs"><application></manifest>',
      '<other/>',
    ]) {
      test('throws ManifestException for "$bad"', () {
        expect(
          () => addLoaderProvider(bad),
          throwsA(
            isA<ManifestException>().having(
              (e) => e.message,
              'message',
              isNotEmpty,
            ),
          ),
        );
      });
    }
  });
}
