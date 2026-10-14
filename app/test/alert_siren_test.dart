import 'package:flutter_test/flutter_test.dart';
import 'package:dishadoot/ble/guide_link.dart';
import 'package:dishadoot/trek/alert_siren.dart';

/// The siren is what makes an SOS reach a leader whose phone is in a pocket,
/// so its rules are worth pinning: it sounds while an alert is open, a
/// silence lasts only for that alert, and a second person in trouble overrides
/// the silence.
void main() {
  // The simulator loads the bundled trails through the asset bundle.
  TestWidgetsFlutterBinding.ensureInitialized();

  late GuideLink link;
  late AlertSiren siren;
  var buzzes = 0;

  setUp(() async {
    buzzes = 0;
    link = GuideLink.instance;
    siren = AlertSiren.instance
      ..reset()
      ..buzz = () async => buzzes++;
    await link.startSimulator(realTime: false);
    expect(link.sim, isNotNull, reason: link.status);
  });

  tearDown(() async {
    siren.reset();
    await link.disconnect();
  });

  /// Runs the simulator, lets its roster reach the app, then shows the siren
  /// the result -- as the listener registered in GuideLink.init() does on a
  /// real phone.
  Future<void> run(double seconds) async {
    for (var t = 0; t < seconds * 5; t++) {
      link.sim!.step(200);
      await Future<void>.delayed(Duration.zero);
    }
    siren.onUpdate(link);
  }

  test('sounds while an SOS is open and stops when it clears', () async {
    await run(2);
    expect(siren.sounding, isFalse);
    expect(buzzes, 0);

    link.sim!.pressSos(link.sim!.nodes[3]!);
    await run(1);
    expect(siren.sounding, isTrue);
    expect(buzzes, 1, reason: 'the first buzz is immediate');

    link.sim!.standDown(link.sim!.nodes[3]!);
    await run(1);
    expect(siren.sounding, isFalse);
  });

  test('silence holds for that alert, and a second SOS overrides it', () async {
    await run(2);
    link.sim!.pressSos(link.sim!.nodes[3]!);
    await run(1);
    siren.silence();
    expect(siren.sounding, isFalse);
    expect(siren.silenced, isTrue);

    await run(20); // still open, still silent
    expect(siren.sounding, isFalse);

    link.sim!.pressSos(link.sim!.nodes[2]!); // someone else, now
    await run(1);
    expect(siren.sounding, isTrue);
    expect(siren.silenced, isFalse);

    link.sim!.standDown(link.sim!.nodes[2]!);
    link.sim!.standDown(link.sim!.nodes[3]!);
    await run(1);
    expect(siren.sounding, isFalse);
    expect(siren.silenced, isFalse, reason: 'ready for the next one');
  });

  test('an off-trail alert buzzes once, not continuously', () async {
    await run(2);
    await link.setDrift(3, 150);
    await run(20);
    expect(siren.sounding, isFalse);
    expect(buzzes, 1);
    await run(20);
    expect(buzzes, 1);
  });
}
