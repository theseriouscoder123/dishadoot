import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dishadoot/ble/guide_link.dart';
import 'package:dishadoot/screens/home_screen.dart';
import 'package:dishadoot/theme.dart';

/// The screens, driven by the simulator, checked for what a leader would
/// actually see. These exist because every screen was once built `const` and
/// read GuideLink without listening to it -- Flutter never rebuilds an
/// identical const widget, so the SOS banner never appeared and the Log tab
/// looked dead. Unit tests of the data could not catch that; only these can.
void main() {
  late GuideLink link;

  Future<void> boot(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2280);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);

    link = GuideLink.instance;
    await tester.runAsync(() => link.startSimulator(realTime: false));
    await tester.pumpWidget(
      MaterialApp(theme: buildTrekTheme(), home: const HomeScreen()),
    );
    await run(tester, 3);
  }

  Future<void> shutdown(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => link.disconnect());
    await tester.pump();
  }

  testWidgets('an SOS raised after the screen is up shows the banner', (
    tester,
  ) async {
    await boot(tester);
    expect(find.text('Dismiss'), findsNothing);

    link.sim!.pressSos(link.sim!.nodes[3]!);
    await run(tester, 2);
    expect(find.text('SOS from Node 3'), findsOneWidget);

    link.sim!.standDown(link.sim!.nodes[3]!);
    await run(tester, 2);
    expect(find.text('SOS from Node 3'), findsNothing);

    await shutdown(tester);
  });

  testWidgets('the Log tab lists each trek as its own file', (tester) async {
    await boot(tester);
    await tester.runAsync(() => link.startTrek());
    await run(tester, 10);
    await tester.runAsync(() => link.stopTrek());
    await run(tester, 1);

    await tester.tap(find.text('Log'));
    await run(tester, 1);
    await tester.runAsync(() async {
      await link.refreshLogs();
      // The simulator streams the list on real timers, 25 ms apart.
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await run(tester, 1);

    expect(find.text('Trek 1 · Ridge Line'), findsOneWidget);
    expect(find.text('1 trek on the card'), findsOneWidget);

    await shutdown(tester);
  });

  // Hardware report: dragging the poll slider threw "_elements.contains
  // (element)" while roster updates kept rebuilding Setup under it.
  testWidgets('the poll slider survives being dragged through roster updates', (
    tester,
  ) async {
    await boot(tester);
    expect(find.text('Setup'), findsWidgets, reason: 'Setup is the first tab');

    final slider = find.byKey(const ValueKey('poll-interval'));
    await tester.scrollUntilVisible(
      slider,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    final gesture = await tester.startGesture(tester.getCenter(slider));
    for (var i = 0; i < 10; i++) {
      await gesture.moveBy(const Offset(12, 0));
      await run(tester, 1); // a roster notification every second
    }
    await gesture.up();
    await run(tester, 1);

    expect(tester.takeException(), isNull);
    expect(link.snapshot!.pollSeconds, isNot(15));

    await shutdown(tester);
  });

  testWidgets('Start trek from Setup moves to the Trek tab and locks Setup', (
    tester,
  ) async {
    await boot(tester);
    await tester.tap(find.text('Start trek'));
    await run(tester, 1);
    // The pre-flight sheet: nobody is named, so it offers "Start anyway".
    await tester.tap(find.text('Start anyway'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await run(tester, 2);

    expect(link.trekRunning, isTrue);
    expect(find.text('Trek in progress'), findsWidgets);
    expect(find.text('Pause'), findsWidgets);
    expect(find.text('End'), findsWidgets);

    await tester.tap(find.text('Setup'));
    await run(tester, 1);
    expect(
      find.text(
        'Setup is locked while the trek is running. End the trek to change it.',
      ),
      findsOneWidget,
    );

    await shutdown(tester);
  });

  testWidgets('pause, resume, then End trek shows the trek complete screen', (
    tester,
  ) async {
    await boot(tester);
    await tester.runAsync(() => link.startTrek());
    await run(tester, 3);
    expect(find.text('Trek in progress'), findsWidgets);

    await tester.tap(find.text('Pause').first);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await run(tester, 2);
    expect(link.trekPaused, isTrue);
    expect(find.text('Trek paused'), findsWidgets);
    expect(find.text('Resume'), findsWidgets);

    await tester.tap(find.text('Resume').first);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await run(tester, 2);
    expect(link.trekPaused, isFalse);

    await tester.tap(find.text('End').first);
    await run(tester, 1);
    await tester.tap(find.text('End trek')); // the confirmation
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await run(tester, 2);
    expect(find.text('Trek complete'), findsOneWidget);
    expect(find.text('Trek 1 · Ridge Line'), findsOneWidget);

    await tester.tap(find.text('Done'));
    await run(tester, 1);
    expect(find.text('Trek complete'), findsNothing);

    await shutdown(tester);
  });

  testWidgets('the map draws once the trail is known', (tester) async {
    await boot(tester);
    await tester.tap(find.text('Map'));
    await run(tester, 1);
    expect(
      find.text("This phone doesn't have the Guide's trail"),
      findsNothing,
    );
    expect(find.text('Ridge Line'), findsWidgets);

    await tester.runAsync(() => link.setTrail(1));
    await run(tester, 2);
    expect(find.text('Valley Loop'), findsWidgets);

    await shutdown(tester);
  });
}

/// Steps the simulator's own clock, then lets its stream events -- delivered
/// on the real event loop, since the simulator was started in runAsync --
/// reach the app before the frame is pumped.
Future<void> run(WidgetTester tester, int seconds) async {
  final sim = GuideLink.instance.sim!;
  for (var i = 0; i < seconds * 5; i++) {
    sim.step(200);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 200));
  }
}
