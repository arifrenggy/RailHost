import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:railhost/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Limits audit: memory limit, healthcheck path and restart policy
// were stored settings with no enforcement. These tests pin the
// supervisor behaviour that now enforces all three.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Map<String, int> calls;
  late bool probeOk;
  late double rssMb;
  late int? exitCode;
  late bool processAlive;
  late Set<String> startedIds;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store.services.clear();
    store.deployments.clear();
    store.running.clear();
    store.healthFailures.clear();
    store.memoryStrikes.clear();
    store.restartAttempts.clear();
    store.nextRestartAt.clear();
    store.healthySince.clear();
    store.info = {'installed': true};
    calls = {};
    probeOk = true;
    rssMb = 10;
    exitCode = null;
    processAlive = true;
    startedIds = {};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, (call) async {
      calls[call.method] = (calls[call.method] ?? 0) + 1;
      final args = call.arguments is Map
          ? Map<dynamic, dynamic>.from(call.arguments as Map)
          : const {};
      return switch (call.method) {
        'probe' => probeOk,
        'serviceMemory' => rssMb,
        'exitCode' => exitCode,
        'running' => processAlive || startedIds.contains(args['id']),
        'start' => () { startedIds.add(args['id'] as String); return true; }(),
        'logs' => <String>[],
        'readFile' => null,
        _ => true,
      };
    });
  });
  tearDown(() => TestDefaultBinaryMessengerBinding
      .instance.defaultBinaryMessenger
      .setMockMethodCallHandler(engine, null));

  Svc svc({
    int memLimit = 0,
    String health = '/',
    String restart = 'On failure',
  }) {
    final s = Svc('a', 'geosiaga', 'Node.js', 3000, 'node server.mjs',
        proxyPort: 46767,
        memLimit: memLimit,
        health: health,
        restart: restart,
        desiredRunning: true);
    store.services.add(s);
    store.running[s.id] = true;
    store.deployments.add(Deployment('d1', s.id, 1, 'Active', 'Manual'));
    return s;
  }

  test('health path normalization', () {
    expect(normalizeHealthPath(''), '/');
    expect(normalizeHealthPath('healthz'), '/healthz');
    expect(normalizeHealthPath(' /api/health '), '/api/health');
    expect(normalizeHealthPath('/a b'), '/ab');
  });

  test('memory limit: two strikes stop the service, policy schedules',
      () async {
    final s = svc(memLimit: 100);
    rssMb = 250;
    final now = DateTime.fromMillisecondsSinceEpoch(1000000);
    await store.superviseServices(now: now);
    expect(calls['stop'] ?? 0, 0, reason: 'one spike is not a kill');
    expect(store.running[s.id], isTrue);
    await store.superviseServices(now: now);
    expect(calls['stop'], 1);
    expect(store.running[s.id], isFalse);
    expect(store.deployments.first.status, 'Failed');
    expect(store.deployments.first.logs.join(), contains('Memory limit'));
    expect(s.desiredRunning, isTrue,
        reason: 'restart policy still owns it');
    expect(store.nextRestartAt[s.id], greaterThan(now.millisecondsSinceEpoch));
  });

  test('memory under limit never stops', () async {
    final s = svc(memLimit: 512);
    rssMb = 200;
    await store.superviseServices();
    await store.superviseServices();
    expect(calls['stop'] ?? 0, 0);
    expect(store.running[s.id], isTrue);
    expect(store.memoryStrikes[s.id], isNull);
  });

  test('healthcheck: three failures stop, success resets', () async {
    final s = svc(health: '/healthz');
    probeOk = false;
    final now = DateTime.fromMillisecondsSinceEpoch(2000000);
    await store.superviseServices(now: now);
    await store.superviseServices(now: now);
    expect(calls['stop'] ?? 0, 0);
    probeOk = true;
    await store.superviseServices(now: now);
    expect(store.healthFailures[s.id], isNull);
    probeOk = false;
    await store.superviseServices(now: now);
    await store.superviseServices(now: now);
    await store.superviseServices(now: now);
    expect(calls['stop'], 1);
    expect(store.deployments.first.status, 'Failed');
    expect(store.deployments.first.logs.join(), contains('Healthcheck'));
  });

  test('restart On failure: crash restarts, clean exit does not',
      () async {
    final s = svc();
    store.running[s.id] = false;
    exitCode = 1;
    await store.superviseServices(
        now: DateTime.fromMillisecondsSinceEpoch(3000000));
    expect(calls['start'], 1, reason: 'crash was redeployed');
    expect(store.running[s.id], isTrue);
    expect(store.restartAttempts[s.id], 1);

    // Clean exit under On failure: no restart, desired cleared.
    store.running[s.id] = false;
    store.nextRestartAt.remove(s.id);
    exitCode = 0;
    await store.superviseServices(
        now: DateTime.fromMillisecondsSinceEpoch(4000000));
    expect(calls['start'], 1);
    expect(s.desiredRunning, isFalse);
  });

  test('restart Always restarts clean exit; Never never restarts',
      () async {
    final s = svc(restart: 'Always');
    store.running[s.id] = false;
    exitCode = 0;
    await store.superviseServices(
        now: DateTime.fromMillisecondsSinceEpoch(5000000));
    expect(calls['start'], 1);

    final t = Svc('b', 'php-website', 'PHP', 8080, 'php',
        restart: 'Never', desiredRunning: true);
    store.services.add(t);
    store.running[t.id] = false;
    exitCode = 1;
    await store.superviseServices(
        now: DateTime.fromMillisecondsSinceEpoch(6000000));
    expect(calls['start'], 1, reason: 'Never service was not started');
    expect(t.desiredRunning, isFalse);
  });

  test('deliberate Stop is never resurrected', () async {
    final s = svc();
    await store.stop(s);
    expect(s.desiredRunning, isFalse);
    exitCode = 1;
    await store.superviseServices(
        now: DateTime.fromMillisecondsSinceEpoch(7000000));
    expect(calls['start'] ?? 0, 0);
  });

  test('restart budget gives up after max attempts', () async {
    final s = svc();
    store.running[s.id] = false;
    store.restartAttempts[s.id] = Store.maxRestartAttempts;
    exitCode = 1;
    await store.superviseServices(
        now: DateTime.fromMillisecondsSinceEpoch(8000000));
    expect(calls['start'] ?? 0, 0);
    expect(s.desiredRunning, isFalse);
  });

  test('backoff schedule', () {
    expect(Store.restartBackoffSeconds(1), 5);
    expect(Store.restartBackoffSeconds(2), 10);
    expect(Store.restartBackoffSeconds(3), 20);
    expect(Store.restartBackoffSeconds(4), 40);
    expect(Store.restartBackoffSeconds(5), 60);
  });

  test('restoreDesiredServices only restores desired, stop stays stopped',
      () async {
    processAlive = false;
    probeOk = true;
    final wanted = svc(); // desiredRunning true, On failure
    final stopped = Svc('b', 'php-website', 'PHP', 34760, 'php',
        proxyPort: 42001, desiredRunning: false);
    final never = Svc('c', 'static-site', 'Static', 8080, 'python3',
        proxyPort: 42002, restart: 'Never', desiredRunning: true);
    store.services.addAll([stopped, never]);
    store.running[stopped.id] = false;
    store.running[never.id] = false;
    final restored = await store.restoreDesiredServices();
    expect(restored, ['geosiaga']);
    expect(store.running[wanted.id], isTrue);
    expect(store.running[stopped.id], isFalse);
    expect(store.running[never.id], isFalse);
    expect(store.deployments.first.trigger, 'Auto-restart');
    expect(store.activity.join('\n'), contains('Auto-restart restored'));
  });

  test('restoreDesiredServices skips already running service', () async {
    processAlive = true;
    startedIds = {};
    svc();
    final restored = await store.restoreDesiredServices();
    expect(restored, isEmpty);
    expect(calls['start'] ?? 0, 0);
  });

  test('UI engine does not supervise while not resumed', () async {
    final s = svc();
    store.running[s.id] = false;
    exitCode = 1;
    store.backgroundMode = false;
    store.uiResumed = false;
    await store.superviseServices(
        now: DateTime.fromMillisecondsSinceEpoch(1000000));
    expect(calls['start'] ?? 0, 0);
    store.uiResumed = true;
  });
}
