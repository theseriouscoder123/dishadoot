import 'dart:async';

import 'package:flutter/services.dart';

import '../ble/guide_link.dart';

/// Makes the phone insist when someone presses their SOS button.
///
/// A red banner is no use to a leader whose phone is in a jacket pocket, which
/// is where a phone lives on a hill. While any SOS is open this vibrates and
/// plays the system alert tone every couple of seconds, and it keeps doing it
/// until the leader silences it or the alert clears. A new off-trail alert
/// gets one buzz -- worth a look, not worth an alarm.
///
/// Uses the platform's own haptics and alert sound: no extra dependency, no
/// audio file to ship, and it respects the phone's own settings.
class AlertSiren {
  AlertSiren._();
  static final AlertSiren instance = AlertSiren._();

  static const _every = Duration(seconds: 2);

  Timer? _timer;
  bool _silenced = false;
  int _lastSosCount = 0;
  int _lastOffTrailCount = 0;
  int _lastSilentCount = 0;

  /// True while an alert is sounding. The banner offers to silence it.
  bool get sounding => _timer != null;

  /// The leader has heard it. Silence lasts until this alert clears; a fresh
  /// SOS after that sounds again.
  bool get silenced => _silenced;

  /// Test seam: what "make a noise" means. Replaced in tests, which have no
  /// platform to buzz.
  Future<void> Function() buzz = () async {
    // Both, because either one alone can be missed: haptics if the phone is
    // on a table, sound if it is in a pocket.
    await HapticFeedback.heavyImpact();
    await SystemSound.play(SystemSoundType.alert);
  };

  void watch(GuideLink link) => link.addListener(() => onUpdate(link));

  /// One look at the roster. Public so a test can drive it without a radio.
  void onUpdate(GuideLink link) {
    final snap = link.snapshot;
    final sos = snap?.alerting.length ?? 0;
    final offTrail = snap == null
        ? 0
        : snap.nodes.where((n) => n.outOfPath && !n.missing).length;
    final silent = snap == null
        ? 0
        : snap.nodes.where((n) => n.lostContact).length;

    // A newly raised SOS overrides an earlier silence: this is a second
    // person in trouble, not the one the leader has already acknowledged.
    if (sos > _lastSosCount) _silenced = false;
    _lastSosCount = sos;

    if (sos > 0 && !_silenced) {
      _start();
    } else {
      _stop();
      if (sos == 0) _silenced = false;
    }

    // One buzz each, not an alarm: worth looking at the phone for, but the
    // continuous one is reserved for somebody pressing their button.
    if (sos == 0 &&
        (offTrail > _lastOffTrailCount || silent > _lastSilentCount)) {
      unawaited(buzz());
    }
    _lastOffTrailCount = offTrail;
    _lastSilentCount = silent;
  }

  void _start() {
    if (_timer != null) return;
    unawaited(buzz());
    _timer = Timer.periodic(_every, (_) => unawaited(buzz()));
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// From the banner's Silence button.
  void silence() {
    _silenced = true;
    _stop();
  }

  /// On disconnect: nothing to alert about, and a timer must not outlive the
  /// link that started it.
  void reset() {
    _stop();
    _silenced = false;
    _lastSosCount = 0;
    _lastOffTrailCount = 0;
    _lastSilentCount = 0;
  }
}
