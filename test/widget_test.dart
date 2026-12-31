import 'package:flutter_test/flutter_test.dart';
import 'package:lyricbeat_studio/main.dart';

void main() {
  testWidgets('LyricBeat Studio builds', (WidgetTester tester) async {
    await tester.pumpWidget(const LyricBeatApp());
    expect(find.text('LyricBeat Studio'), findsOneWidget);
  });
}
