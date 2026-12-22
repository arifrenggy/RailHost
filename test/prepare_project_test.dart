import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// Regression guards for project preparation. The native prepare script
// lives in MainActivity.kt; these assertions pin the behaviours that
// broke real deploys (a Node app hitting "vite: not found" under
// NODE_ENV=production) and the other stacks anticipated from it.
void main() {
  final kt = File(
          'android/app/src/main/kotlin/com/railhost/arifrenggy/MainActivity.kt')
      .readAsStringSync();
  final dart = File('lib/main.dart').readAsStringSync();

  test('JS build installs devDependencies for npm, yarn and pnpm', () {
    expect(kt, contains('npm install --include=dev'));
    expect(kt, contains('pnpm install --prod=false'));
    expect(kt, contains('yarn install --production=false'));
    expect(kt, contains('pnpm-lock.yaml'));
    expect(kt, contains('yarn.lock'));
  });

  test('missing devDependencies self-heal and are verified in .bin', () {
    expect(kt, contains('Build devDependencies missing'));
    expect(kt, contains('node_modules/.bin'));
    expect(kt, contains('devDependencies still missing after install'));
  });

  test('Laravel detected as PHP before Node, artisan serve command', () {
    final artisan = kt.indexOf('has("artisan")');
    final node = kt.indexOf('has("package.json")');
    expect(artisan, greaterThan(-1));
    expect(artisan, lessThan(node));
    expect(kt, contains('php artisan serve'));
    expect(kt, contains('public/build/manifest.json'));
  });

  test('Composer install, dev only for local env or explicit flag', () {
    expect(kt, contains('composer install --no-interaction'));
    expect(kt, contains('COMPOSER_INCLUDE_DEV'));
    expect(kt, contains('vendor/autoload.php'));
    expect(kt, contains('key:generate'));
  });

  test('Python venv, pip retry with build tools, Django collectstatic', () {
    expect(kt, contains('python3 -m venv .venv'));
    expect(kt, contains('pip install -r requirements.txt'));
    expect(kt, contains('install_build_tools'));
    expect(kt, contains('collectstatic --noinput'));
    expect(kt, contains('RAILHOST_AUTO_MIGRATE'));
  });

  test('Dart prepares PHP/Python too and start PATH uses venv/.bin', () {
    expect(dart, contains("svc.kind == 'PHP'"));
    expect(dart, contains("svc.kind == 'Python'"));
    expect(dart, contains(r'.venv/bin'));
    expect(dart, contains('node_modules/.bin'));
  });

  test('broken npm self-heals: health probe, clean reinstall, cache drop', () {
    // "Class extends value undefined is not a constructor or null":
    // stale npm files from tar-over-tar / apt mixing. Existence checks
    // passed while every install died, so probe for real and repair.
    expect(kt, contains('npm install --dry-run'));
    expect(kt, contains('rm -rf /usr/local/lib/node_modules/npm'));
    expect(kt, contains('/root/.npm/_cacache'));
    expect(kt, contains('repair_js_cache'));
    expect(kt, contains('cleaning'));
    expect(dart, contains('rm -rf /usr/local/lib/node_modules/npm'));
    expect(dart, contains('npm health check passed'));
  });

  test('package.json in a PHP project installs Node before JS step', () {
    final kotlin = File(
            'android/app/src/main/kotlin/com/railhost/arifrenggy/MainActivity.kt')
        .readAsStringSync();
    expect(kotlin, contains('File(dir, "package.json").exists()'));
    expect(kotlin, contains('!ensureNode(c, id)'));
  });

  test('stale build is rebuilt when source is newer', () {
    final kotlin = File(
            'android/app/src/main/kotlin/com/railhost/arifrenggy/MainActivity.kt')
        .readAsStringSync();
    expect(kotlin, contains('.railhost-build-ok'));
    expect(kotlin, contains('-newer .railhost-build-ok'));
    expect(kotlin, isNot(contains('Build output already exists. Skipping build.')));
  });
}
