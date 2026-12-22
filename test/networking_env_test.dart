import 'dart:io';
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
  });

  test('parseEnv and formatEnv round-trip', () {
    final vars = parseEnv('# comment\nAPI_KEY=abc123\nexport NAME="a b"\nEMPTY=\nBAD LINE\n');
    expect(vars['API_KEY'], 'abc123');
    expect(vars['NAME'], 'a b');
    expect(vars.containsKey('BAD'), isFalse);
    expect(parseEnv(formatEnv(vars)), vars);
  });

  test('env comments never become variables, inline comments stripped', () {
    final vars = parseEnv('# Database\n'
        '# DB_HOST=commented-out\n'
        'DB_HOST=127.0.0.1 # local database\n'
        'TOKEN=abc#123\n'
        'NAME="a b" # quoted with note\n'
        "SINGLE='x y' # note\n");
    expect(vars, {
      'DB_HOST': '127.0.0.1',
      'TOKEN': 'abc#123',
      'NAME': 'a b',
      'SINGLE': 'x y',
    });
  });

  test('mergeEnv preserves comments, order and inline notes', () {
    const existing = '# Application settings\n'
        '# FIRMS key from NASA\n'
        'FIRMS_MAP_KEY=old # do not share\n'
        '\n'
        '# VAPID_PUBLIC_KEY=disabled\n'
        'export PORT_HINT=3000\n'
        'REMOVED=gone\n';
    final merged = mergeEnv(existing, {
      'FIRMS_MAP_KEY': 'new',
      'PORT_HINT': '3000',
      'ADDED': 'yes',
    });
    expect(merged, contains('# Application settings'));
    expect(merged, contains('# FIRMS key from NASA'));
    expect(merged, contains('FIRMS_MAP_KEY=new # do not share'));
    expect(merged, contains('# VAPID_PUBLIC_KEY=disabled'));
    expect(merged, contains('export PORT_HINT=3000'));
    expect(merged, isNot(contains('REMOVED')));
    expect(merged, contains('ADDED=yes'));
    expect(parseEnv(merged),
        {'FIRMS_MAP_KEY': 'new', 'PORT_HINT': '3000', 'ADDED': 'yes'});
    // Syncing again is stable (no comment loss, no growth).
    expect(mergeEnv(merged, parseEnv(merged)), merged);
  });

  test('used port is rejected with warning naming the service', () async {
    final a = Svc('a', 'my-app', 'Node.js', 3000, 'node server.mjs');
    final b = Svc('b', 'php-website', 'PHP', 34760, 'php -S 0.0.0.0:\$PORT');
    store.services.addAll([a, b]);
    final warning = await store.portWarning(b, 3000);
    expect(warning, contains('already used by my-app'));
    expect(warning, contains('sudah dipakai'));
    expect(await store.portWarning(b, 0), isNotNull);
  });

  test('legacy local domain fields are dropped on load/save', () {
    final svc = Svc.fromJson({
      'id': 'a', 'name': 'my-app', 'kind': 'Node.js', 'port': 3000,
      'command': 'node', 'domain': 'my-app.railhost.local',
      'domainPrefix': 'my-app',
    });
    final json = svc.toJson();
    expect(json.containsKey('domain'), isFalse);
    expect(json.containsKey('domainPrefix'), isFalse);
  });

  test('tunnel choices include no-login options and ngrok', () {
    expect(Store.tunnelChoices.keys,
        equals(['cloudflare', 'localhost.run', 'ngrok']));
    final svc = Svc('a', 'my-app', 'Node.js', 3000, 'node',
        tunnelChoice: 'cloudflare');
    expect(store.tunnelCommand(svc), contains('cloudflared'));
    expect(store.tunnelCommand(svc), contains('127.0.0.1:3000'));
    expect(Svc('b', 'x', 'PHP', 8080, 'php').tunnelChoice, 'cloudflare');
    final migrated = Svc.fromJson({
      ...svc.toJson(),
      'tunnelChoice': 'removed-provider',
      'tunnelUrl': 'https://stale.example.invalid',
    });
    expect(migrated.tunnelChoice, 'cloudflare');
    expect(migrated.tunnelUrl, isEmpty);
  });

  // Regression 0.4.29: localhost.run log mentions admin.localhost.run
  // (account page) before the real *.app.lhr.life address, and the old
  // generic regex returned the admin login page as the tunnel URL.
  test('tunnel URL extraction is provider-specific', () {
    expect(
        Store.extractTunnelUrl('localhost.run', [
          'create an account, see https://localhost.run/docs/forever-free/',
          'For a long-lived domain, get a plan at [https://admin.localhost.run/].',
          'The free tier is busy, so 16a86301ee99aa.app.lhr.life is being slowed',
        ]),
        'https://16a86301ee99aa.app.lhr.life');
    expect(
        Store.extractTunnelUrl('localhost.run',
            ['tunneled with tls termination, https://abc123.lhr.life']),
        'https://abc123.lhr.life');
    expect(
        Store.extractTunnelUrl('cloudflare', [
          'https://admin.localhost.run/',
          'https://moved-rich-photos-gordon.trycloudflare.com',
        ]),
        'https://moved-rich-photos-gordon.trycloudflare.com');
    expect(Store.extractTunnelUrl('removed-provider',
        ['your url is: https://example.invalid']), isNull);
  });

  // Regression: Node service LAN address was :46767 (stable proxy port)
  // while the tunnel pointed at the internal process port :58499, so
  // the public URL did not follow the address the user sees and broke
  // when the process port moved. Tunnels target the proxy port.
  test('tunnel targets the stable proxy port, not the process port', () {
    final svc = Svc('a', 'my-app', 'Node.js', 58499, 'node server.mjs',
        proxyPort: 46767);
    for (final provider in Store.tunnelChoices.keys) {
      final cmd = store.tunnelCommand(svc, provider);
      expect(cmd, contains('46767'), reason: provider);
      expect(cmd, isNot(contains('58499')), reason: provider);
    }
  });

  test('every tunnel provider has an installable package', () {
    for (final provider in Store.tunnelChoices.keys) {
      final pkg = store.tunnelPackage(provider);
      expect(pkg, isNotNull, reason: provider);
      expect(pkg!.group, 'Tools', reason: provider);
      expect(pkg.options.first.script.isNotEmpty ||
          pkg.packages.isNotEmpty, isTrue, reason: provider);
    }
    expect(store.tunnelPackage('cloudflare')!.binary, 'cloudflared');
    expect(store.tunnelPackage('localhost.run')!.binary, 'ssh');
    expect(store.tunnelInstalled('cloudflare'), isFalse);
    store.pkgStatus['Cloudflared'] = 'cloudflared version 2026';
    expect(store.tunnelInstalled('cloudflare'), isTrue);
    store.pkgStatus.remove('Cloudflared');
  });

  // Regression: a tunnel provider hung forever on "Opening tunnel…"
  // with no progress, log or error. Attempts now time out and retry
  // the other no-login provider.
  test('tunnel timeout retries other providers and reports progress',
      () async {
    store.info = {'installed': true};
    store.tunnelAttemptTimeout = const Duration(seconds: 2);
    addTearDown(() =>
        store.tunnelAttemptTimeout = const Duration(seconds: 45));
    final started = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, (call) async {
      final args = Map<dynamic, dynamic>.from(call.arguments as Map);
      switch (call.method) {
        case 'start':
          started.add(args['id'] as String);
          return true;
        case 'logs':
          return (args['id'] as String).contains('localhost.run')
              ? ['tunneled with tls termination, https://abc123.app.lhr.life']
              : ['Connecting to Cloudflare quick tunnel...'];
        case 'running':
          return true; // first provider hangs, never reports a URL
        case 'probe':
        case 'ensureProxy':
          return true;
        case 'stop':
          started.add('stop:${args['id']}');
          return true;
      }
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, null));
    final svc = Svc('a', 'my-app', 'Node.js', 58847, 'node server.mjs',
        tunnelChoice: 'cloudflare');
    store.services.add(svc);
    store.running[svc.id] = true;
    await store.startTunnel(svc);
    final starts = started.where((x) => !x.startsWith('stop:')).toList();
    expect(starts.first, contains('cloudflare'));
    expect(starts[1], contains('localhost.run'));
    // Failed attempt process is really stopped (per-provider id).
    expect(started, contains('stop:tunnel-a-cloudflare'));
    expect(svc.tunnelUrl, 'https://abc123.app.lhr.life');
    expect(svc.tunnelChoice, 'localhost.run');
    expect(store.tunnelBusy, isEmpty);
  });

  // Regression: tunnel opened while the Node service was Stopped, giving a
  // public URL that never connects. Probe first, refuse honestly.
  test('tunnel refuses when service is not answering', () async {
    store.info = {'installed': true};
    var starts = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, (call) async {
      if (call.method == 'start') starts++;
      if (call.method == 'probe') return false;
      return true;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, null));
    final svc = Svc('a', 'my-app', 'Node.js', 58499, 'node',
        proxyPort: 46767);
    store.services.add(svc);
    store.running[svc.id] = true; // stale Online flag
    await store.startTunnel(svc);
    expect(starts, 0);
    expect(svc.tunnelUrl, isEmpty);
    expect(store.running[svc.id], isFalse);
    expect(store.tunnelError[svc.id], contains('Deploy'));
  });

  testWidgets('lifecycle buttons only appear on Deployments tab',
      (tester) async {
    final svc = Svc('a', 'my-app', 'Node.js', 3000, 'node server.mjs',
        proxyPort: 46767, vars: {'A': '2'}, appliedVars: {'A': '1'});
    store.services.add(svc);
    store.running[svc.id] = true;
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      store.running.remove(svc.id);
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: ServiceSheet(svc: svc)),
    ));
    await tester.pump();
    expect(find.text('Restart'), findsOneWidget);
    expect(find.text('Stop'), findsOneWidget);
    expect(find.text('Deploy changes'), findsOneWidget);

    await tester.tap(find.text('Settings'));
    await tester.pump();
    expect(find.text('Restart'), findsNothing);
    expect(find.text('Stop'), findsNothing);
    expect(find.text('Deploy changes'), findsNothing);

    await tester.tap(find.text('Variables'));
    await tester.pump();
    expect(find.text('Restart'), findsNothing);
    expect(find.text('Stop'), findsNothing);
    expect(find.text('Deploy changes'), findsOneWidget);
  });

  test('staged banner hides during deploy and stays gone after failure',
      () async {
    final svc = Svc('a', 'my-app', 'Node.js', 3000, 'node server.mjs',
        proxyPort: 46767, vars: {'A': '2'}, appliedVars: {'A': '1'});
    store.services.add(svc);
    expect(store.varsStaged(svc), isTrue);
    // While deploying, the banner is hidden.
    store.deploying.add(svc.id);
    expect(store.varsStaged(svc), isFalse);
    store.deploying.remove(svc.id);
    expect(store.varsStaged(svc), isTrue);
    // A deploy attempt that fails still clears the staged state.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, (call) async {
      return switch (call.method) {
        'ensureRuntime' => false, // deploy fails in Building
        'logs' => <String>[],
        _ => null,
      };
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, null));
    await store.deploy(svc, 'Variable changes');
    expect(store.deployments.first.status, 'Failed');
    expect(store.varsStaged(svc), isFalse);
    // A new edit stages changes again.
    svc.vars['A'] = '3';
    expect(store.varsStaged(svc), isTrue);
  });

  // Regression: Networking showed the internal process port 58499
  // while the address the user opens was the public port 46767, and
  // Save randomized the public port instead of applying the field.
  test('public port field semantics: save applies candidate exactly',
      () async {
    store.info = {'installed': true};
    final svc = Svc('a', 'my-app', 'Node.js', 58499, 'node server.mjs',
        proxyPort: 46767);
    store.services.add(svc);
    store.running[svc.id] = true;
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, (call) async {
      calls.add(call.method);
      return switch (call.method) {
        'portFree' => true,
        'probe' => true,
        _ => true,
      };
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, null));
    expect(store.publicPort(svc), 46767);
    expect(await store.savePublicPort(svc, 47000), isNull);
    expect(svc.proxyPort, 47000);
    expect(svc.port, 58499, reason: 'internal port untouched');
    expect(calls, contains('ensureProxy'));
    expect(calls, isNot(contains('start')),
        reason: 'no redeploy for a public port move');
    expect(await store.savePublicPort(svc, 58499), contains('internal'));
    expect(svc.proxyPort, 47000);
  });

  testWidgets('Networking shows public port, Random is candidate only',
      (tester) async {
    store.info = {'installed': true};
    final svc = Svc('a', 'my-app', 'Node.js', 58499, 'node server.mjs',
        proxyPort: 46767);
    store.services.add(svc);
    store.running[svc.id] = true;
    tester.view.physicalSize = const Size(1400, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, (call) async {
      return switch (call.method) {
        'portFree' => true,
        'probe' => true,
        'packageStatus' => {'installed': false, 'version': ''},
        _ => true,
      };
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, null));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: SingleChildScrollView(child: ServiceSettingsTab(svc: svc))),
    ));
    await tester.pump();
    await tester.scrollUntilVisible(find.text('Save port'), 300,
        scrollable: find.byType(Scrollable).first);
    await tester.pump();
    final portField = tester.widget<TextField>(find.ancestor(
        of: find.text('Public port'), matching: find.byType(TextField)));
    expect(portField.controller!.text, '46767');
    expect(find.text('Save domain'), findsNothing);
    expect(find.text('Local domain'), findsNothing);
    expect(find.textContaining('railhost.local'), findsNothing);

    await tester.ensureVisible(find.text('Random port'));
    await tester.tap(find.text('Random port'));
    await tester.pump();
    expect(portField.controller!.text, isNot('46767'));
    expect(svc.proxyPort, 46767, reason: 'candidate not applied');
    expect(find.textContaining('Candidate only'), findsWidgets);

    portField.controller!.text = '47000';
    await tester.ensureVisible(find.text('Save port'));
    await tester.tap(find.text('Save port'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(svc.proxyPort, 47000);
    expect(svc.port, 58499);
    expect(find.textContaining('Public port saved: 47000'), findsOneWidget);
  });

  test('.env is no longer ignored by default', () {
    expect(Svc('a', 'x', 'PHP', 1, 'php').ignoreEnv, isFalse);
  });

  // Regression 0.4.17: Node service had no .env (renamed aside earlier), so env
  // sync probing readFile('.env') crashed the app on Variables/deploy.
  // Missing file must come back null and the ignored file be restored.
  test('env sync with missing .env restores ignored file, no crash', () async {
    store.info = {'installed': true};
    String? written;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, (call) async {
      final args = Map<dynamic, dynamic>.from(call.arguments as Map);
      if (call.method == 'readFile') {
        return args['path'] == '.env.railhost-ignored'
            ? 'FIRMS_MAP_KEY=abc\n' : null;
      }
      if (call.method == 'writeFile') { written = args['content'] as String; return true; }
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, null));
    final svc = Svc('a', 'my-app', 'Node.js', 3000, 'node server.mjs');
    store.services.add(svc);
    final msg = await store.syncEnvFromFile(svc);
    expect(msg, contains('copied to .env'));
    expect(svc.vars['FIRMS_MAP_KEY'], 'abc');
    expect(written, contains('FIRMS_MAP_KEY=abc'));
  });

  // Regression: deleting a Node service left its folder in Ubuntu, so the
  // re-import became my-app-2. Delete must go through the native
  // full-delete and drop references from other services.
  test('deleteService removes service and references completely', () async {
    store.info = {'installed': true};
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, (call) async {
      calls.add(call.method);
      if (call.method == 'deleteService') {
        final args = Map<dynamic, dynamic>.from(call.arguments as Map);
        expect(args['name'], 'my-app');
        expect(args.containsKey('domain'), isFalse);
        return {'ok': true, 'appDeleted': true, 'dataDeleted': true};
      }
      if (call.method == 'orphanScan') return [];
      if (call.method == 'exec') return '';
      if (call.method == 'writeFile') return true;
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, null));
    final nodeApp = Svc('a', 'my-app', 'Node.js', 3000, 'node server.mjs');
    final other = Svc('b', 'php-website', 'PHP', 34760, 'php',
        vars: {'DATABASE_URL': r'${{my-app.DATABASE_URL}}', 'KEEP': '1'});
    store.services.addAll([nodeApp, other]);
    store.deployments.add(Deployment('d1', 'a', 0, 'Active', 'Manual'));
    await store.deleteService(nodeApp);
    expect(calls, contains('deleteService'));
    expect(store.services.map((x) => x.name), ['php-website']);
    expect(store.deployments, isEmpty);
    expect(other.vars.containsKey('DATABASE_URL'), isFalse);
    expect(other.vars['KEEP'], '1');
    expect(store.orphanFolders, isEmpty);
  });

  // Regression: the LAN URL changed on every restart because the proxy
  // bound an ephemeral port. The proxy port is allocated once,
  // persisted in JSON, and ensureProxyPort never moves a valid one.
  test('proxy port is stable and persisted', () {
    final a = Svc('a', 'laravel', 'PHP', 41435, 'php artisan serve');
    store.services.add(a);
    final allocated = store.ensureProxyPort(a);
    expect(allocated, greaterThan(0));
    expect(allocated, isNot(a.port));
    expect(store.ensureProxyPort(a), allocated); // restart: same
    final restored = Svc.fromJson(a.toJson());
    expect(restored.proxyPort, allocated);
    expect(store.serviceUrl(a), contains(':$allocated'));
    // Another service cannot take the reserved proxy port.
    final b = Svc('b', 'my-app', 'Node.js', 3000, 'node');
    store.services.add(b);
    expect(store.randomFreePort(exclude: b), isNot(allocated));
  });

  // Regression Laravel: .env.example placeholders (APP_KEY=) were
  // imported into Variables and overwrote the generated key.
  test('empty example values are not imported', () {
    final vars = parseEnv('APP_KEY=\nDB_PORT=3306\nDB_PASSWORD=\n',
        skipEmpty: true);
    expect(vars, {'DB_PORT': '3306'});
    expect(parseEnv('APP_KEY=\n'), {'APP_KEY': ''}); // raw editor keeps
  });

  // Regression Laravel: Pakai database only set DATABASE_URL, which
  // Laravel does not read. It must also fill DB_* references.
  test('linkDatabase fills DB_* for Laravel', () {
    final db = Svc('d', 'mariadb-2', 'Database', 21802, '',
        engine: 'mariadb', dbName: 'mariadb_2', dbUser: 'railhost',
        dbPassword: 'secret');
    final app = Svc('a', 'laravel', 'PHP', 41435, 'php artisan serve');
    store.services.addAll([db, app]);
    store.linkDatabase(app, db);
    expect(app.vars['DATABASE_URL'], r'${{mariadb-2.DATABASE_URL}}');
    expect(app.vars['DB_CONNECTION'], 'mysql');
    expect(app.vars['DB_PORT'], r'${{mariadb-2.PORT}}');
    expect(app.vars['DB_DATABASE'], r'${{mariadb-2.NAME}}');
    final resolved = store.resolveVars(app);
    expect(resolved['DB_HOST'], '127.0.0.1');
    expect(resolved['DB_PORT'], '21802');
    expect(resolved['DB_DATABASE'], 'mariadb_2');
    expect(resolved['DB_USERNAME'], 'railhost');
  });

  // Rename must move folders (native) and rewrite
  // ${{old. references everywhere; port/proxyPort stay put.
  test('renameService updates references, port stable', () async {
    store.info = {'installed': true};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, (call) async {
      if (call.method == 'renameService') return {'ok': true};
      if (call.method == 'exec') return '';
      if (call.method == 'writeFile') return true;
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, null));
    final db = Svc('d', 'mariadb-2', 'Database', 21802, '',
        engine: 'mariadb');
    final app = Svc('a', 'laravel', 'PHP', 41435, 'php',
        proxyPort: 42000,
        vars: {'DB_PORT': r'${{mariadb-2.PORT}}'});
    store.services.addAll([db, app]);
    store.sharedVars['X'] = r'${{mariadb-2.HOST}}';
    expect(await store.renameService(db, 'db-main'), isNull);
    expect(db.name, 'db-main');
    expect(db.port, 21802);
    expect(app.vars['DB_PORT'], r'${{db-main.PORT}}');
    expect(store.sharedVars['X'], r'${{db-main.HOST}}');
    expect(await store.renameService(app, 'db-main'), contains('already used'));
  });

  // Regression: every deployment card showed the service's one live
  // log buffer, so a new successful deploy replaced the old failed
  // deploy's log. Each deployment now keeps its own saved log.
  test('deployment logs are preserved per deployment', () {
    final failed = Deployment('d1', 'a', 1, 'Failed', 'Manual',
        logs: ['vite: not found']);
    final ok = Deployment('d2', 'a', 2, 'Active', 'Manual',
        logs: ['built in 2s', 'listening']);
    final restoredFailed = Deployment.fromJson(failed.toJson());
    final restoredOk = Deployment.fromJson(ok.toJson());
    expect(restoredFailed.logs, ['vite: not found']);
    expect(restoredOk.logs, ['built in 2s', 'listening']);
  });

  testWidgets('old deployment card shows its own saved log', (tester) async {
    final svc = Svc('a', 'my-app', 'Node.js', 3000, 'node');
    store.services.add(svc);
    store.deployments
      ..clear()
      ..addAll([
        Deployment('d2', 'a', 2000, 'Active', 'Manual',
            logs: ['new success line']),
        Deployment('d1', 'a', 1000, 'Failed', 'Manual',
            logs: ['old failure line']),
      ]);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: SingleChildScrollView(
          child: DeploymentsTab(svc: svc))),
    ));
    // Open the older (second) card's logs.
    await tester.tap(find.text('View logs').last);
    await tester.pump();
    expect(find.textContaining('old failure line'), findsOneWidget);
    expect(find.textContaining('new success line'), findsNothing);
    expect(find.textContaining('saved with this deployment'), findsOneWidget);
  });

  test('multiple projects: create, move service, delete project', () async {
    store.projects = [Project('p1', 'my-project', favorite: true)];
    store.activeProjectId = 'p1';
    final svc = Svc('a', 'laravel', 'PHP', 41435, 'php', projectId: 'p1');
    store.services.add(svc);
    final second = store.createProject('toko');
    expect(store.activeProject.name, 'toko');
    expect(store.projectServices, isEmpty);
    store.moveService(svc, second);
    expect(store.projectServices, [svc]);
    store.projectName = 'toko-online'; // rename active project
    expect(second.name, 'toko-online');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, (call) async {
      if (call.method == 'deleteService') return {'ok': true};
      if (call.method == 'orphanScan') return [];
      if (call.method == 'exec') return '';
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, null));
    await store.deleteProject(second);
    expect(store.projects.length, 1);
    expect(store.activeProject.name, 'my-project');
    expect(store.services, isEmpty);
  });

  test('custom domain hostname validation and duplicates', () {
    expect(normalizeCustomDomain('app.example.com'),
        'app.example.com');
    expect(normalizeCustomDomain('https://App.Example.Com/path'),
        'app.example.com');
    expect(normalizeCustomDomain('my-app'), isEmpty);
    expect(normalizeCustomDomain('localhost'), isEmpty);
    expect(normalizeCustomDomain('127.0.0.1'), isEmpty);
    expect(normalizeCustomDomain('-bad.example.com'), isEmpty);
    expect(normalizeCustomDomain('bad_domain.example.com'), isEmpty);
    expect(normalizeCustomDomain('example.123'), isEmpty);
    final a = Svc('a', 'my-app', 'Node.js', 3000, 'node',
        customDomain: 'app.example.com');
    final b = Svc('b', 'lain', 'PHP', 8080, 'php');
    store.services.addAll([a, b]);
    expect(store.customDomainWarning(b, 'app.example.com'),
        contains('sudah dipakai'));
    expect(store.customDomainWarning(b, 'toko.arifrenggy.site'), isNull);
    expect(store.customDomainWarning(b, 'bukan domain'), isNotNull);
    expect(store.customDomainUrl(a), 'https://app.example.com');
  });

  test('custom tunnel token never in command or logs', () async {
    store.info = {'installed': true};
    const token = 'SECRET-TOKEN-VALUE-123';
    final svc = Svc('a', 'my-app', 'Node.js', 58499, 'node server.mjs',
        proxyPort: 46767,
        customDomain: 'app.example.com',
        cfTunnelToken: token);
    store.services.add(svc);
    expect(store.customTunnelCommand(), isNot(contains(token)));
    expect(store.customTunnelCommand(), contains('cloudflared tunnel'));
    expect(store.sanitizeCustomLog(svc, ['token $token bocor']),
        ['token [token disembunyikan] bocor']);
    Map<dynamic, dynamic>? startArgs;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, (call) async {
      return switch (call.method) {
        'probe' => true,
        'start' => () {
            startArgs = Map<dynamic, dynamic>.from(call.arguments as Map);
            return true;
          }(),
        'logs' => [
            'INF Registered tunnel connection connIndex=0',
            'debug $token',
          ],
        'running' => true,
        _ => true,
      };
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, null));
    store.customDomainProbe = (host) async => 200;
    addTearDown(() => store.customDomainProbe = null);
    await store.startCustomDomain(svc);
    expect(svc.customTunnelRunning, isTrue);
    expect(store.customStatus[svc.id], contains('bekerja'));
    // Token only in env, never in the command string or shown log.
    expect(startArgs!['command'], isNot(contains(token)));
    expect((startArgs!['env'] as Map)['TUNNEL_TOKEN'], token);
    expect(store.customLog[svc.id]!.join('\n'), isNot(contains(token)));
    expect(store.activity.join('\n'), isNot(contains(token)));
  });

  test('custom domain pending is reported honestly, not working',
      () async {
    store.info = {'installed': true};
    final svc = Svc('a', 'my-app', 'Node.js', 58499, 'node',
        proxyPort: 46767,
        customDomain: 'app.example.com',
        cfTunnelToken: 'token-abc');
    store.services.add(svc);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, (call) async {
      return switch (call.method) {
        'probe' => true,
        'start' => true,
        'logs' => ['INF Registered tunnel connection connIndex=0'],
        'running' => true,
        _ => true,
      };
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, null));
    store.customDomainProbe = (host) async => 530;
    addTearDown(() => store.customDomainProbe = null);
    await store.startCustomDomain(svc);
    expect(store.customStatus[svc.id], contains('belum menjawab'));
    expect(store.customStatus[svc.id], isNot(contains('bekerja:')));
    expect(await store.verifyCustomDomain(svc), contains('belum menjawab'));
  });

  testWidgets('Networking lists custom domain URL when running',
      (tester) async {
    store.info = {'installed': true};
    final svc = Svc('a', 'my-app', 'Node.js', 58499, 'node server.mjs',
        proxyPort: 46767,
        customDomain: 'app.example.com',
        cfTunnelToken: 'token-abc',
        customTunnelRunning: true);
    store.services.add(svc);
    store.running[svc.id] = true;
    tester.view.physicalSize = const Size(1400, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, (call) async {
      return switch (call.method) {
        'packageStatus' => {'installed': true, 'version': 'x'},
        _ => true,
      };
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, null));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: SingleChildScrollView(child: ServiceSettingsTab(svc: svc))),
    ));
    await tester.pump();
    expect(find.text('https://app.example.com'), findsWidgets);
    await tester.scrollUntilVisible(
        find.text('Custom domain (domain sendiri)'), 300,
        scrollable: find.byType(Scrollable).first);
    await tester.pump();
    expect(find.text('Save custom domain'), findsOneWidget);
    expect(find.text('Stop custom domain'), findsOneWidget);
    expect(find.textContaining('localhost:46767'), findsWidgets);
    // Token field is masked.
    final tokenField = tester.widget<TextField>(find.ancestor(
        of: find.text('Cloudflare Tunnel token (rahasia)'),
        matching: find.byType(TextField)));
    expect(tokenField.obscureText, isTrue);
  });

  test('stop, delete, rename and port change close every tunnel', () {
    final dart = File('lib/main.dart').readAsStringSync();
    expect(dart, contains('Future<void> stopExposure(Svc svc)'));
    // Four call sites: stop, delete, rename, port change.
    expect('stopExposure(svc)'.allMatches(dart).length,
        greaterThanOrEqualTo(4));
    final kotlin = File(
            'android/app/src/main/kotlin/com/railhost/arifrenggy/MainActivity.kt')
        .readAsStringSync();
    expect(kotlin, contains('stopExposureProcesses'));
    expect(kotlin, contains('tunnel-\$id-cloudflare'));
    expect(kotlin, contains('custom-\$id'));
  });

  test('tunnel status is validated on load, dead tunnels cleared', () {
    final dart = File('lib/main.dart').readAsStringSync();
    expect(dart, contains('validateTunnelStatus'));
    expect(dart, contains('await validateTunnelStatus();'));
  });
}
