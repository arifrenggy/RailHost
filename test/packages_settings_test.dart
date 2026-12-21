import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:railhost/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store.services.clear();
    store.sharedVars.clear();
    store.pkgBusy.clear();
    store.pkgVersions.clear();
    store.info = {};
  });

  test('packages offer version choices with real install scripts', () {
    final php = packages.firstWhere((p) => p.name == 'PHP');
    expect(php.options.map((v) => v.label),
        containsAll(['8.3 (Ubuntu)', '8.4', '8.2', '8.1']));
    expect(php.options[1].script, contains('ppa:ondrej/php'));
    expect(php.options[1].script, contains('php8.4-cli'));

    final node = packages.firstWhere((p) => p.name == 'Node.js');
    expect(node.options.map((v) => v.label),
        containsAll(['22 LTS', '24', '20 LTS']));
    expect(node.options.first.script, contains('latest-v22.x'));
    expect(node.options.first.script, contains('sha256sum -c'));

    final python = packages.firstWhere((p) => p.name == 'Python 3');
    expect(python.options.length, greaterThanOrEqualTo(3));
    final pg = packages.firstWhere((p) => p.name == 'PostgreSQL');
    expect(pg.options.map((v) => v.label), containsAll(['16 (Ubuntu)', '17', '15']));
  });

  test('packages are grouped Runtime, Database, Tools', () {
    expect(packageGroups, ['Runtime', 'Database', 'Tools']);
    List<String> names(String g) =>
        packages.where((p) => p.group == g).map((p) => p.name).toList();
    expect(names('Runtime'), containsAll(['PHP', 'Node.js', 'Python 3']));
    expect(names('Database'),
        containsAll(['MariaDB', 'PostgreSQL', 'SQLite', 'Redis']));
    expect(names('Tools'), containsAll(
        ['Git', 'Composer', 'Nginx', 'Cloudflared',
         'OpenSSH client', 'ngrok']));
    // Every package belongs to exactly one known group.
    expect(packages.every((p) => packageGroups.contains(p.group)), isTrue);
  });

  test('every package has an uninstall script, data untouched', () {
    for (final pkg in packages) {
      final script = uninstallScript(pkg);
      expect(script, isNotEmpty, reason: pkg.name);
      expect(script, isNot(contains('/root/data/')), reason: pkg.name);
      expect(script, isNot(contains('rm -rf /root')), reason: pkg.name);
    }
    final php = packages.firstWhere((p) => p.name == 'PHP');
    expect(uninstallScript(php), contains('php8.4-*'));
    final node = packages.firstWhere((p) => p.name == 'Node.js');
    expect(uninstallScript(node), contains('/usr/local/bin/node'));
    // System Python must survive: apt depends on it.
    final python = packages.firstWhere((p) => p.name == 'Python 3');
    expect(uninstallScript(python), isNot(contains('remove -y python3 ')));
    expect(uninstallScript(python), contains('system Python 3.12 stays'));
    final cf = packages.firstWhere((p) => p.name == 'Cloudflared');
    expect(uninstallScript(cf), contains('rm -f /usr/local/bin/cloudflared'));
  });

  test('servicesUsingPackage warns about dependent services', () {
    store.services.addAll([
      Svc('a', 'geosiaga', 'Node.js', 3000, 'node server.mjs',
          tunnelChoice: 'cloudflare'),
      Svc('b', 'casestock-php', 'PHP', 8080, 'php -S 0.0.0.0:\$PORT',
          tunnelChoice: 'localhost.run'),
      Svc('c', 'mariadb', 'Database', 3306, '', engine: 'mariadb',
          tunnelChoice: 'ngrok'),
    ]);
    Pkg pkg(String n) => packages.firstWhere((p) => p.name == n);
    expect(store.servicesUsingPackage(pkg('Node.js')).map((s) => s.name),
        ['geosiaga']);
    expect(store.servicesUsingPackage(pkg('PHP')).map((s) => s.name),
        ['casestock-php']);
    expect(store.servicesUsingPackage(pkg('MariaDB')).map((s) => s.name),
        ['mariadb']);
    expect(store.servicesUsingPackage(pkg('Cloudflared')).map((s) => s.name),
        ['geosiaga']);
    expect(store.servicesUsingPackage(pkg('Git')), isEmpty);
  });

  testWidgets('installed package shows Uninstall with confirmation',
      (tester) async {
    store.info = {'installed': true};
    store.pkgStatus['Git'] = 'git version 2.43.0';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, (call) async {
      if (call.method == 'packageStatus') {
        return {'installed': false, 'version': ''};
      }
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, null));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: PackagesPage(done: () {})),
    ));
    await tester.pump();
    await tester.scrollUntilVisible(find.text('Uninstall'), 200,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Uninstall'), findsOneWidget);
    await tester.ensureVisible(find.text('Uninstall'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Uninstall'));
    await tester.pumpAndSettle();
    expect(find.text('Uninstall Git?'), findsOneWidget);
    expect(find.textContaining('No service uses Git'), findsOneWidget);
    expect(find.textContaining('/root/data is not deleted'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Uninstall Git?'), findsNothing);
  });

  testWidgets('Projects dashboard does not show service URLs', (tester) async {
    store.services.add(Svc('a1', 'geosiaga', 'Node.js', 3000, 'node server.mjs'));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: ProjectsPage(open: () {}, newService: () {})),
    ));
    expect(find.text('geosiaga'), findsWidgets);
    expect(find.textContaining('127.0.0.1'), findsNothing);
    expect(find.textContaining(':3000'), findsNothing);
  });

  testWidgets('Project Settings has full sections', (tester) async {
    store.services.add(Svc('a1', 'geosiaga', 'Node.js', 3000, 'node server.mjs'));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: Builder(builder: (context) => ElevatedButton(
          onPressed: () => showProjectSettings(context),
          child: const Text('open')))),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    for (final s in ['General', 'Services', 'Variables', 'Usage',
        'Observability', 'Activity', 'Danger']) {
      expect(find.text(s), findsWidgets, reason: s);
    }
    await tester.tap(find.text('Variables'));
    await tester.pumpAndSettle();
    expect(find.text('Shared Variables'), findsWidgets);
    await tester.tap(find.text('Services'));
    await tester.pumpAndSettle();
    expect(find.text('Deploy all'), findsOneWidget);
  });

  testWidgets('Volumes page lists volume, mount path and actions',
      (tester) async {
    store.lang = 'en';
    store.projects = [Project('p1', 'my-project', favorite: true)];
    store.activeProjectId = 'p1';
    final svc = Svc('a1', 'mariadb', 'Database', 3306, '',
        engine: 'mariadb', projectId: 'p1');
    store.services.add(svc);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, (call) async {
      if (call.method == 'volumeInfo') {
        return {
          'mariadb': {
            'exists': true, 'bytes': 1048576, 'files': 12,
            'modified': DateTime.now().millisecondsSinceEpoch,
            'path': '/root/data/mariadb',
          }
        };
      }
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, null));
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: VolumesPage()),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Volumes'), findsWidgets);
    expect(find.text('mariadb-volume'), findsOneWidget);
    expect(find.textContaining('/root/data/mariadb'), findsWidgets);
    expect(find.textContaining('/root/apps/mariadb'), findsWidgets);
    expect(find.text('Backup ZIP'), findsOneWidget);
    expect(find.text('Empty volume'), findsOneWidget);
    expect(find.textContaining('Why are there apps and data'),
        findsOneWidget);
    expect(pageNames, contains('Volumes'));
  });

  // Regression: renaming had no visible Save button (it hid inside the
  // Update button at the bottom of Settings).
  testWidgets('service Settings shows Save name beside the name field',
      (tester) async {
    store.lang = 'en';
    final svc = Svc('a1', 'geosiaga', 'Node.js', 3000, 'node server.mjs');
    store.services.add(svc);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: SingleChildScrollView(
          child: ServiceSettingsTab(svc: svc))),
    ));
    expect(find.text('Service name'), findsOneWidget);
    expect(find.text('Save name'), findsOneWidget);
    await tester.enterText(find.byType(TextField).at(1), 'geosiaga-baru');
    await tester.pump();
    expect(find.text('Save name'), findsOneWidget);
  });
}