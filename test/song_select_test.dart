import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:key_listener/recents.dart';
import 'package:key_listener/ui/song_select_page.dart';

void main() {
  testWidgets(
      'song select with recents AND a loaded song coexists without '
      'scroll-controller conflicts (landscape phone size)', (tester) async {
    tester.view.physicalSize = const Size(2400, 1080); // 800x360 logical
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const MaterialApp(
      home: SongSelectPage(initialRecents: [
        RecentSong('old song', '/nonexistent/old.mid'),
        RecentSong('older song', '/nonexistent/older.mid'),
      ]),
    ));
    await tester.pump();
    expect(find.text('old song'), findsOneWidget);

    // Load the demo song: both scrollables (recents + track chips) now exist.
    await tester.tap(find.text('Demo'));
    await tester.pump();

    expect(find.text('Start'), findsOneWidget);
    expect(find.text('Wait for me'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
