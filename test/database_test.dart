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

  test('MariaDB service auto-sets Railway-style variables', () {
    final db = store.createDatabase('mariadb');
    expect(db.isDatabase, isTrue);
    expect(db.port, inInclusiveRange(10000, 59999));
    expect(db.dbUser, 'railhost');
    expect(db.dbPassword.length, 20);
    expect(db.vars['MYSQLHOST'], '127.0.0.1');
    expect(db.vars['MYSQLDATABASE'], db.dbName);
    expect(db.vars['DATABASE_URL'], contains('mysql://railhost:'));
    expect(db.vars['DATABASE_URL'], contains('@127.0.0.1:${db.port}/'));
    expect(db.command, contains('/root/data/${db.name}/mysql'));
    expect(db.command, contains('CREATE DATABASE'));
    // Regression: Ubuntu Base had no localhost in /etc/hosts, so
    // mariadb-install-db aborted in resolveip and the old script still
    // started MariaDB on a datadir without privilege tables.
    expect(db.command, contains('127.0.0.1 localhost railhost'));
    expect(db.command, contains('HOSTNAME=railhost'));
    expect(db.command, contains('--force'));
    expect(db.command, contains('--skip-test-db'));
    expect(db.command, contains('--auth-root-authentication-method=normal'));
    expect(db.command, contains('mysql.partial-'));
    expect(db.command, contains('privilege tables missing'));
    expect(db.command, contains('--innodb-buffer-pool-size=32M'));
    expect(db.command, contains('--skip-name-resolve'));
    // App user on every host form, never root over TCP.
    expect(db.command, isNot(contains("'railhost'@'%'")));
    expect(db.command, contains('--bind-address=127.0.0.1'));
    expect(db.command, contains("'railhost'@'localhost'"));
    expect(db.command, contains("'railhost'@'127.0.0.1'"));
    expect(db.command, contains('GRANT ALL PRIVILEGES'));
  });

  test('PostgreSQL and SQLite variables and commands', () {
    final pg = store.createDatabase('postgresql');
    expect(pg.vars['PGUSER'], 'postgres');
    expect(pg.vars['DATABASE_URL'], startsWith('postgresql://postgres:'));
    expect(pg.command, contains('initdb'));
    expect(pg.command, contains('setpriv'));
    final lite = store.createDatabase('sqlite');
    expect(lite.port, 0);
    expect(lite.vars['DATABASE_URL'], 'sqlite:///root/data/sqlite/sqlite.db');
    expect(lite.command, contains('sqlite3 /root/data/sqlite/sqlite.db'));
  });

  test('second database gets unique name and port', () {
    final a = store.createDatabase('mariadb');
    final b = store.createDatabase('mariadb');
    expect(b.name, isNot(a.name));
    expect(b.port, isNot(a.port));
    expect(b.port, inInclusiveRange(10000, 59999));
  });

  test('variable references resolve to database connection values', () {
    final db = store.createDatabase('postgresql');
    final app = Svc('app1', 'my-app', 'Node.js', 3000, 'node server.mjs',
        vars: {'DATABASE_URL': '\${{postgresql.DATABASE_URL}}',
               'PGHOST': '\${{postgresql.PGHOST}}',
               'PGPASSWORD': '\${{postgresql.PGPASSWORD}}'});
    store.services.add(app);
    final resolved = store.resolveVars(app);
    expect(resolved['DATABASE_URL'], store.dbUrl(db));
    expect(resolved['PGHOST'], '127.0.0.1');
    expect(resolved['PGPASSWORD'], db.dbPassword);
  });

  test('projects get random collision-free ports', () {
    final a = store.addImported(
        {'name': 'my-app', 'kind': 'Node.js', 'port': 3000, 'command': 'node server.mjs', 'files': 3});
    final b = store.addImported(
        {'name': 'php-site', 'kind': 'PHP', 'port': 8080, 'command': 'php -S 0.0.0.0:\$PORT', 'files': 2});
    expect(a.port, inInclusiveRange(10000, 59999));
    expect(b.port, inInclusiveRange(10000, 59999));
    expect(b.port, isNot(a.port));
    final t = addFromTemplate(templates.first)!;
    expect(t.port, inInclusiveRange(10000, 59999));
    expect({a.port, b.port, t.port}.length, 3);
    // Public URL uses the stable proxy port, allocated once.
    expect(a.proxyPort, greaterThan(0));
    expect(store.serviceUrl(a), 'http://127.0.0.1:${a.proxyPort}');
  });

  test('legacy database service is normalized with credentials', () {
    final legacy = Svc('old', 'mariadb', 'Database', 3306, 'sleep infinity');
    store.normalizeDatabase(legacy);
    expect(legacy.engine, 'mariadb');
    expect(legacy.dbPassword, isNotEmpty);
    expect(legacy.vars['DATABASE_URL'], contains('mysql://'));
    expect(legacy.command, isNot(contains('sleep infinity')));
    // Existing root-user MariaDB services are repaired to the app user.
    final oldRoot = Svc('old2', 'mariadb', 'Database', 3306, '', dbUser: 'root', dbPassword: 'x');
    store.normalizeDatabase(oldRoot, refreshVars: true);
    expect(oldRoot.dbUser, 'railhost');
    expect(oldRoot.vars['MYSQLUSER'], 'railhost');
  });

  test('Redis requires password and databases bind loopback only', () {
    final redis = store.createDatabase('redis');
    expect(redis.dbPassword, isNotEmpty);
    expect(redis.vars['REDISPASSWORD'], redis.dbPassword);
    expect(redis.vars['REDIS_URL'], contains(Uri.encodeComponent(redis.dbPassword)));
    expect(redis.vars['REDIS_URL'], contains('@127.0.0.1:'));
    expect(redis.command, contains('--bind 127.0.0.1'));
    expect(redis.command, contains('--protected-mode yes'));
    expect(redis.command, contains('--requirepass'));
    expect(redis.command, isNot(contains(redis.dbPassword)));
    expect(redis.command, isNot(contains('0.0.0.0')));
    final pg = store.createDatabase('postgresql');
    expect(pg.command, contains('-h 127.0.0.1'));
    expect(pg.command, isNot(contains('-h 0.0.0.0')));
    expect(pg.vars['DATABASE_PUBLIC_URL'], contains('@127.0.0.1:'));
  });

  test('database commands carry no password and logs mask secrets', () {
    final db = store.createDatabase('mariadb');
    expect(db.command, isNot(contains(db.dbPassword)));
    expect(db.command, contains('MYSQLPASSWORD'));
    final pg = store.createDatabase('postgresql');
    expect(pg.command, isNot(contains(pg.dbPassword)));
    final app = Svc('a1', 'app', 'Node.js', 3000, 'node server.js',
        vars: {'API_KEY': 'supersecretvalue'});
    store.services.add(app);
    expect(store.maskSecrets('key is supersecretvalue ok'),
        'key is [secret hidden] ok');
    expect(store.maskSecrets('mysql://user:hunter2@127.0.0.1/db'),
        'mysql://user:[secret hidden]@127.0.0.1/db');
    expect(store.maskSecrets('db pass ${db.dbPassword}'),
        'db pass [secret hidden]');
  });
}
