import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:railhost/main.dart';

void main() {
  test('inherited Android groups get Ubuntu group names', () {
    final kt = File(
            'android/app/src/main/kotlin/com/railhost/arifrenggy/MainActivity.kt')
        .readAsStringSync();
    // PRoot -0 fakes uid/gid 0 but Android supplementary groups remain;
    // without /etc/group entries login bash printed one
    // "groups: cannot find name for group ID" line per inherited GID.
    expect(kt, contains('File("/proc/self/status")'));
    expect(kt, contains('it.startsWith("Groups:")'));
    expect(kt, contains('File(root, "etc/group")'));
    expect(kt, contains('3003 -> "inet"'));
    expect(kt, contains('"android_gid_\$gid"'));
    // Prompt and colors from the previous terminal fix stay in place.
    expect(kt, contains(r"root@railhost\[\e[0m\]"));
    expect(kt, contains("alias ls='ls --color=auto'"));
  });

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

  test('fish default shell, base packages, full-path prompt', () {
    final kotlin = File(
            'android/app/src/main/kotlin/com/railhost/arifrenggy/MainActivity.kt')
        .readAsStringSync();
    expect(kotlin, contains('ensureBasePackages'));
    expect(kotlin, contains('fish nano curl wget'));
    expect(kotlin, contains('fish_prompt'));
    expect(kotlin, contains('root@railhost'));
    expect(kotlin, contains('/usr/bin/fish'));
    final dart = File('lib/main.dart').readAsStringSync();
    expect(dart, contains('installBase'));
    expect(dart, contains('baseReady'));
  });
}
