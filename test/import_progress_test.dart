import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:railhost/main.dart';

void main() {
  test('import percent prefers bytes, falls back to files', () {
    final s = Store();
    s.startImport('Import ZIP');
    s.updateImport({'stage': 'Extracting ZIP', 'filesDone': 3,
      'filesTotal': 0, 'bytesDone': 50, 'bytesTotal': 200,
      'current': 'app/main.py'});
    expect(s.importPercent, 0.25);
    expect(s.importStage, 'Extracting ZIP');
    s.updateImport({'filesDone': 1, 'filesTotal': 4,
      'bytesDone': 0, 'bytesTotal': 0});
    expect(s.importPercent, 0.25);
    s.finishImport('Import failed: boom');
    expect(s.importRunning, isFalse);
    expect(s.importError, contains('boom'));
  });

  testWidgets('banner shows stage, percent, files, size, cancel',
      (tester) async {
    store.startImport('Import folder');
    store.updateImport({'stage': 'Copying folder', 'filesDone': 5,
      'filesTotal': 10, 'bytesDone': 1048576, 'bytesTotal': 2097152,
      'current': 'src/app.js'});
    await tester.pumpWidget(const MaterialApp(
        home: Scaffold(body: ImportProgressBanner())));
    expect(find.textContaining('Copying folder'), findsOneWidget);
    expect(find.text('50%'), findsOneWidget);
    expect(find.textContaining('5/10 files'), findsOneWidget);
    expect(find.textContaining('src/app.js'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
    store.finishImport();
  });
}
