import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:railhost/main.dart';

void main() {
  test('page menu keeps an icon for every page', () {
    expect(pageNames.length, 8);
    expect(pageIcons.length, pageNames.length);
    expect(pageNames[3], 'Volumes');
    expect(pageIcons[3], Icons.storage);
    expect(pageIcons[4], Icons.terminal);
  });

  testWidgets('More terminal settings opens with logo and font controls',
      (tester) async {
    var font = 24;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ptyChannel, (call) async {
      if (call.method == 'getFontSize') return font;
      if (call.method == 'setFontSize') {
        font = call.arguments['size'] as int;
        return font;
      }
      return true;
    });
    await tester.pumpWidget(MaterialApp(home: Builder(
      builder: (context) => Scaffold(body: TextButton(
        onPressed: () => showTerminalMore(context, 'pty-test'),
        child: const Text('open'))),
    )));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(RailMark), findsOneWidget);
    expect(find.textContaining('Font size:'), findsOneWidget);
    expect(find.text('Paste'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.add));
    await tester.pumpAndSettle();
    expect(font, 26);
  });
}
