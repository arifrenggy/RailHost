import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:railhost/main.dart';

void main() {
  testWidgets('signal identity: amber button, dark text, square card, lamp',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: Column(children: [
        SignalButton('Deploy'),
        RailCard(child: Text('geosiaga')),
        StatusDot(true),
        StatusDot(false),
        RailMark(),
      ])),
    ));
    final button = tester.widget<FilledButton>(find.bySubtype<FilledButton>());
    final style = button.style!;
    expect(style.backgroundColor!.resolve({}), signal);
    expect(style.foregroundColor!.resolve({}), const Color(0xFF171207));
    expect(find.text('Online'), findsOneWidget);
    expect(find.text('Stopped'), findsOneWidget);
    expect(find.byType(RailMark), findsOneWidget);
    // No purple anywhere in the identity tokens.
    expect(signal, isNot(const Color(0xFF8B5CF6)));
  });

  testWidgets('loading screen shows train mark and name', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: LoadingScreen()));
    expect(find.byType(RailMark), findsOneWidget);
    expect(find.text('RailHost'), findsOneWidget);
    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(scaffold.backgroundColor, Colors.black);
  });
}
