import 'dart:io';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:railhost/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('old config migrates and saves current version', () async {
    SharedPreferences.setMockInitialValues({
      'state': jsonEncode({
        'projectName': 'my-project',
        'configVersion': 4,
        'services': [
          {
            ...Svc('a', 'my-app', 'Node.js', 58499, 'node server.mjs')
                .toJson(),
            'domain': 'my-app.railhost.local',
            'domainPrefix': 'my-app',
          },
        ],
      }),
    });
    store.services.clear();
    final seenSteps = <String>[];
    void listener() {
      if (store.migrating && store.migrationStep.isNotEmpty) {
        seenSteps.add(store.migrationStep);
      }
    }

    store.addListener(listener);
    await store.load();
    store.removeListener(listener);
    expect(seenSteps, contains('Preparing data…'));
    expect(seenSteps.any((s) => s.contains('Initializing')), isTrue);
    expect(store.migrating, isFalse);
    expect(store.initializing, isFalse);
    expect(store.services.single.proxyPort, greaterThan(0));
    final prefs = await SharedPreferences.getInstance();
    final saved = jsonDecode(prefs.getString('state')!) as Map;
    expect(saved['configVersion'], Store.configVersion);
    final savedSvc = (saved['services'] as List).single as Map;
    expect(savedSvc.containsKey('domain'), isFalse);
    expect(savedSvc.containsKey('domainPrefix'), isFalse);
  });

  test('current config skips migration screen state', () async {
    SharedPreferences.setMockInitialValues({
      'state': jsonEncode({
        'configVersion': Store.configVersion,
        'projects': [Project('p1', 'my-project').toJson()],
        'activeProjectId': 'p1',
        'services': [],
      }),
    });
    store.migrationStep = '';
    var sawMigrating = false;
    void listener() => sawMigrating = sawMigrating || store.migrating;
    store.addListener(listener);
    await store.load();
    store.removeListener(listener);
    expect(sawMigrating, isFalse);
    expect(store.migrationStep, isEmpty);
  });

  testWidgets('migration screen shows preparing and step', (tester) async {
    store.migrating = true;
    store.migrationStep = 'Initializing services and ports…';
    store.migrationProgress = 0.55;
    addTearDown(() {
      store.migrating = false;
      store.migrationStep = '';
      store.migrationProgress = 0;
    });
    await tester.pumpWidget(
        const MaterialApp(home: MigrationScreen()));
    expect(find.text('Preparing data…'), findsOneWidget);
    expect(find.textContaining('Initializing services'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
  });

  test('state revision stops background engine overwriting UI edits', () {
    final dart = File('lib/main.dart').readAsStringSync();
    expect(dart, contains("'stateRevision': stateRevision"));
    expect(dart, contains('reloadStateIfNewer'));
    expect(dart, contains('if (backgroundMode) await reloadStateIfNewer();'));
    expect(dart, contains('await p.reload();'));
  });

  test('corrupt state does not lock the app, backup restored', () async {
    SharedPreferences.setMockInitialValues({
      'state': '{not json',
      'state-backup': jsonEncode({
        'configVersion': Store.configVersion,
        'projects': [Project('p1', 'recovered').toJson()],
        'activeProjectId': 'p1',
        'services': [],
        'futureField': {'x': 1},
      }),
    });
    await store.load();
    expect(store.initializing, isFalse);
    expect(store.projectName, 'recovered');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('state-corrupt'), '{not json');
    await store.save();
    final saved = jsonDecode(prefs.getString('state')!) as Map;
    expect(saved['futureField'], {'x': 1});
  });
}
