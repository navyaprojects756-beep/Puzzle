import 'package:flutter_test/flutter_test.dart';

import 'package:puzzle_league/main.dart';

void main() {
  testWidgets('shows the Solo Play home screen', (WidgetTester tester) async {
    await tester.pumpWidget(const PuzzleLeagueApp());

    expect(find.text('Puzzle League'), findsNWidgets(2));
    expect(find.text('Solo Play'), findsOneWidget);

    await tester.tap(find.text('Solo Play'));
    await tester.pumpAndSettle();
    expect(find.text('Choose image'), findsOneWidget);
  });
}
