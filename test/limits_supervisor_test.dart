import 'dart:async';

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
    store.healthFailureSince.clear();
    store.deploying.clear();
    store.deployGeneration.clear();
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
        'probe' => probeOk || startedIds.isNotEmpty,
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
    final s = Svc('a', 'my-app', 'Node.js', 3000, 'node server.mjs',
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
    expect(s.nextRestartAt, greaterThan(now.millisecondsSinceEpoch));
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

  test('healthcheck: five failures over 30s stop, success resets', () async {
    final s = svc(health: '/healthz');
    probeOk = false;
    var now = DateTime.fromMillisecondsSinceEpoch(2000000);
    await store.superviseServices(now: now);
    await store.superviseServices(now: now);
    expect(calls['stop'] ?? 0, 0);
    probeOk = true;
    await store.superviseServices(now: now);
    expect(store.healthFailures[s.id], isNull);
    probeOk = false;
    for (var i = 0; i < 4; i++) {
      await store.superviseServices(now: now);
      now = now.add(const Duration(seconds: 10));
    }
    expect(calls['stop'] ?? 0, 0,
        reason: 'four failures / under the span is not a kill');
    await store.superviseServices(now: now);
    expect(calls['stop'], 1);
    expect(store.deployments.first.status, 'Failed');
    expect(store.deployments.first.logs.join(), contains('Healthcheck'));
  });

  test('restart On failure: crash restarts, clean exit does not',
      () async {
    final s = svc();
    store.running[s.id] = false;
    processAlive = false;
    probeOk = false;
    exitCode = 1;
    await store.superviseServices(
        now: DateTime.fromMillisecondsSinceEpoch(3000000));
    expect(calls['start'], 1, reason: 'crash was redeployed');
    expect(store.running[s.id], isTrue);
    expect(s.restartAttempts, 1);

    // Clean exit under On failure: no restart, desired cleared.
    store.running[s.id] = false;
    startedIds.clear();
    s.nextRestartAt = 0;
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
    processAlive = false;
    probeOk = false;
    exitCode = 0;
    await store.superviseServices(
        now: DateTime.fromMillisecondsSinceEpoch(5000000));
    expect(calls['start'], 1);

    final t = Svc('b', 'php-website', 'PHP', 8080, 'php',
        restart: 'Never', desiredRunning: true);
    store.services.add(t);
    store.running[t.id] = false;
    s.desiredRunning = false;
    startedIds.clear();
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
    processAlive = false;
    probeOk = false;
    s.restartAttempts = Store.maxRestartAttempts;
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
    expect(restored, ['my-app']);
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


  test('stale not-running flag does not redeploy a live service', () async {
    final s = svc();
    store.running[s.id] = false; // stale flag
    processAlive = true; // but the process is actually alive
    exitCode = 1;
    await store.superviseServices(
        now: DateTime.fromMillisecondsSinceEpoch(9000000));
    expect(calls['start'] ?? 0, 0);
    expect(store.running[s.id], isTrue);
    expect(store.deployments.length, 1, reason: 'no duplicate Building');
  });

  test('no exit code right after deploy is not a crash', () async {
    final s = svc();
    store.running[s.id] = false;
    processAlive = false;
    probeOk = false;
    exitCode = null;
    s.lastDeployAt = 10000000;
    await store.superviseServices(
        now: DateTime.fromMillisecondsSinceEpoch(10010000));
    expect(calls['start'] ?? 0, 0);
    expect(s.desiredRunning, isTrue);
  });

  test('restart budget persists in service JSON', () {
    final s = svc();
    s.restartAttempts = 4;
    s.nextRestartAt = 123456;
    final restored = Svc.fromJson(s.toJson());
    expect(restored.restartAttempts, 4);
    expect(restored.nextRestartAt, 123456);
  });

  test('native deploy claim denied creates no deployment', () async {
    final s = svc();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, (call) async {
      calls[call.method] = (calls[call.method] ?? 0) + 1;
      return switch (call.method) {
        'claimDeploy' => 0, // other engine is deploying
        'logs' => <String>[],
        _ => true,
      };
    });
    final before = store.deployments.length;
    final ok = await store.deploy(s, 'Restart policy');
    expect(ok, isFalse);
    expect(store.deployments.length, before);
    expect(calls['start'] ?? 0, 0);
  });


  test('Stop during Building cancels the deploy', () async {
    final s = svc();
    final gate = Completer<void>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(engine, (call) async {
      calls[call.method] = (calls[call.method] ?? 0) + 1;
      return switch (call.method) {
        'prepareProject' => () async { await gate.future; return true; }(),
        'logs' => <String>[],
        'readFile' => null,
        'deployCancelled' => 0,
        _ => true,
      };
    });
    final deploying = store.deploy(s, 'Manual deploy');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(store.deployments.first.status, 'Building');
    await store.stop(s);
    gate.complete();
    await deploying;
    expect(calls['start'] ?? 0, 0,
        reason: 'cancelled deploy must not start the service');
    expect(store.deployments.first.status, 'Removed');
    expect(s.desiredRunning, isFalse);
    expect(store.running[s.id], isFalse);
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
