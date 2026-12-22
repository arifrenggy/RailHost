import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:railhost/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store.services.clear();
    store.sharedVars.clear();
  });

  test('New service database choices cover all four engines', () {
    expect(databaseChoices.map((c) => c.$2),
        ['mariadb', 'postgresql', 'sqlite', 'redis']);
  });

  test('framework templates have kind, command, vars and scaffold', () {
    expect(frameworkTemplates.map((t) => t.id),
        ['laravel', 'express', 'flask', 'django', 'fastapi', 'nextjs']);
    for (final t in frameworkTemplates) {
      expect(t.command, isNotEmpty, reason: t.id);
      expect(t.vars, isNotEmpty, reason: t.id);
      final script = templateScaffoldScript(t.id, 'my-app');
      expect(script, contains('.railhost-template'), reason: t.id);
      expect(script, contains('/root/apps/my-app'), reason: t.id);
    }
    expect(templateScaffoldScript('laravel', 'laravel'),
        contains('composer create-project'));
    // Regression (Redroid run 50973355076): fresh Ubuntu has no curl,
    // so downloading Composer died with "curl: not found". The
    // scaffold must install its prerequisites before using them.
    final laravel = templateScaffoldScript('laravel', 'laravel');
    expect(laravel, contains('Installing Laravel prerequisites'));
    expect(laravel, contains('curl ca-certificates unzip git'));
    expect(laravel.indexOf('Installing Laravel prerequisites'),
        lessThan(laravel.indexOf('getcomposer.org')));
    expect(laravel, contains('Installing Composer...'));
    expect(templateScaffoldScript('django', 'django'),
        contains('django-admin startproject'));
    expect(templateScaffoldScript('express', 'express'),
        contains('"express"'));
    expect(templateScaffoldScript('nextjs', 'nextjs'),
        contains('"next"'));
    expect(templateScaffoldScript('unknown', 'x'), isEmpty);
  });

  test('creating a template sets template id, vars and unique name', () {
    final django = frameworkTemplates.firstWhere((t) => t.id == 'django');
    final first = addFromTemplate(django)!;
    expect(first.name, 'django');
    expect(first.template, 'django');
    expect(first.kind, 'Python');
    expect(first.vars['DJANGO_SECRET_KEY'], isNotEmpty);
    expect(store.varsStaged(first), isFalse);
    final second = addFromTemplate(django)!;
    expect(second.name, 'django-2');
    expect(second.vars['DJANGO_SECRET_KEY'],
        isNot(first.vars['DJANGO_SECRET_KEY']));
    // Template id survives save/load.
    expect(Svc.fromJson(first.toJson()).template, 'django');
  });

  test('deploy runs the scaffold before preparation, logs attached', () {
    final dart = File('lib/main.dart').readAsStringSync();
    final scaffoldAt = dart.indexOf('templateScaffoldScript(svc.template');
    final prepareAt = dart.indexOf("'prepareProject'");
    expect(scaffoldAt, greaterThan(-1));
    expect(scaffoldAt, lessThan(prepareAt));
    expect(dart, contains("sectionTitle('Database')"));
    expect(dart, contains("sectionTitle('Templates')"));
  });

  test('unique service names after sanitization, seeds exist', () {
    store.services.add(Svc('x1', 'my-app', 'Node.js', 3000, 'node server.js'));
    expect(store.uniqueServiceName('My App!'), 'my-app-2');
    expect(store.uniqueServiceName('  '), 'service');
    final dart = File('lib/main.dart').readAsStringSync();
    expect(dart, contains("test -f server.js"));
    expect(dart, contains("test -f app.py"));
    expect(dart, contains('Deploy failed:'));
  });
}
