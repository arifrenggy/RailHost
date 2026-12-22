import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:railhost/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store.services.clear();
    store.info = {'installed': true};
    store.projects = [
      Project('p1', 'zebra', createdAt: 100, updatedAt: 300),
      Project('p2', 'Alpha', createdAt: 200, updatedAt: 100),
      Project('p3', 'middle', createdAt: 300, updatedAt: 200),
    ];
    store.activeProjectId = 'p1';
    store.projectsSort = 'Recent';
    store.projectsGrid = true;
  });

  test('sortedProjects Recent/Creation/Alphabetical actually order', () {
    expect(store.sortedProjects('Recent').map((p) => p.name),
        ['zebra', 'middle', 'Alpha']);
    expect(store.sortedProjects('Creation').map((p) => p.name),
        ['zebra', 'Alpha', 'middle']);
    expect(store.sortedProjects('Alphabetical').map((p) => p.name),
        ['Alpha', 'middle', 'zebra']);
    expect(store.sortedProjects('Alphabetical', 'alp').map((p) => p.name),
        ['Alpha']);
  });

  test('project timestamps persist; legacy gets order fallback', () {
    final p = Project('px', 'x', createdAt: 123, updatedAt: 456);
    final restored = Project.fromJson(p.toJson());
    expect(restored.createdAt, 123);
    expect(restored.updatedAt, 456);
    final legacy = Project.fromJson({'id': 'p9', 'name': 'old'});
    expect(legacy.createdAt, 0); // load() assigns index fallback
  });

  testWidgets('sort chips reorder cards and grid/list toggle switches',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: ProjectsPage(open: () {}, newService: () {})),
    ));
    await tester.pump();
    double y(String name) => tester.getTopLeft(find.text(name)).dy;
    double x(String name) => tester.getTopLeft(find.text(name)).dx;
    // Grid default, Recent: zebra first (left), middle second (right).
    expect(find.byType(GridView), findsOneWidget);
    expect(x('zebra'), lessThan(x('middle')));
    expect(y('zebra'), y('middle'));

    await tester.tap(find.text('Alphabetical'));
    await tester.pump();
    expect(store.projectsSort, 'Alphabetical');
    expect(x('Alpha'), lessThan(x('middle')));
    expect(y('Alpha'), y('middle'));
    expect(y('zebra'), greaterThan(y('Alpha')));

    await tester.tap(find.text('Creation'));
    await tester.pump();
    expect(x('zebra'), lessThan(x('Alpha')));

    // Toggle to list: no GridView, cards stack vertically.
    await tester.tap(find.byIcon(Icons.view_list));
    await tester.pump();
    expect(store.projectsGrid, isFalse);
    expect(find.byType(GridView), findsNothing);
    expect(y('zebra'), lessThan(y('Alpha')));
    expect(y('Alpha'), lessThan(y('middle')));

    await tester.tap(find.byIcon(Icons.grid_view));
    await tester.pump();
    expect(find.byType(GridView), findsOneWidget);
  });

  test('shared variables and environment are per project', () {
    final a = Project('pa', 'a', environment: 'production',
        sharedVars: {'MODE': 'a'});
    final b = Project('pb', 'b', environment: 'staging',
        sharedVars: {'MODE': 'b'});
    store.projects = [a, b];
    store.activeProjectId = 'pa';
    final svcB = Svc('sb', 'svc-b', 'Node.js', 3000, 'node server.js',
        projectId: 'pb');
    store.services = [svcB];
    expect(store.environment, 'production');
    expect(store.sharedVars['MODE'], 'a');
    expect(store.resolveVars(svcB)['MODE'], 'b');
    final round = Project.fromJson(b.toJson());
    expect(round.environment, 'staging');
    expect(round.sharedVars['MODE'], 'b');
  });
}
