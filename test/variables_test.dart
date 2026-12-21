import 'package:flutter/material.dart';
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

  testWidgets('New Variable opens a clear name and value form', (tester) async {
    final svc = Svc('app1', 'geosiaga', 'Node.js', 3000, 'node server.mjs');
    store.services.add(svc);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: SingleChildScrollView(child: VariablesTab(svc: svc))),
    ));

    expect(find.text('+ Shared Variable'), findsNothing);
    expect(find.textContaining('value or'), findsNothing);

    await tester.tap(find.text('New Variable').first);
    await tester.pumpAndSettle();

    expect(find.text('Tambah variabel / New variable'), findsOneWidget);
    expect(find.text('Nama variabel / Variable name'), findsOneWidget);
    expect(find.text('Isi / Value'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, 'api_key');
    await tester.enterText(find.byType(TextField).last, 'abc123');
    await tester.tap(find.text('Simpan / Save'));
    await tester.pumpAndSettle();

    expect(svc.vars['API_KEY'], 'abc123');
    expect(find.text('API_KEY'), findsOneWidget);
  });
}
