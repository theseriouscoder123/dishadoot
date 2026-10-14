import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

/// The four things the app needs from a Guide, whatever it is behind them.
///
/// [BleTransport] is the real node over Bluetooth; SimTransport is the
/// in-app simulator. GuideLink cannot tell them apart, which is the point:
/// every screen, decoder and command path the simulator exercises is the one
/// a real trek uses.
abstract class GuideTransport {
  bool get simulated;
  int get mtu;

  Stream<List<int>> get roster;
  Stream<List<int>> get log;
  Stream<int> get mtuChanges;

  /// Fires once if the link drops without [close] being called.
  Stream<void> get dropped;

  Future<List<int>> readConfig();
  Future<List<int>> readRoster();
  Future<void> writeConfig(Uint8List data);
  Future<void> close();
}

class BleTransport implements GuideTransport {
  BleTransport({
    required this.device,
    required this._config,
    required this._roster,
    required this._log,
  }) {
    _subs.add(
      device.connectionState.listen((s) {
        if (s == BluetoothConnectionState.disconnected && !_closing) {
          _dropped.add(null);
        }
      }),
    );
  }

  final BluetoothDevice device;
  final BluetoothCharacteristic _config;
  final BluetoothCharacteristic _roster;
  final BluetoothCharacteristic _log;
  final _subs = <StreamSubscription>[];
  final _dropped = StreamController<void>.broadcast();
  bool _closing = false;

  /// Subscribes to both notifying characteristics. Separate from the
  /// constructor so the caller can attach listeners to [roster] and [log]
  /// first and not miss the notification the Guide sends on subscribe.
  Future<void> enableNotifications() async {
    await _roster.setNotifyValue(true);
    await _log.setNotifyValue(true);
  }

  @override
  bool get simulated => false;

  @override
  int get mtu => device.mtuNow;

  @override
  Stream<List<int>> get roster => _roster.onValueReceived;

  @override
  Stream<List<int>> get log => _log.onValueReceived;

  @override
  Stream<int> get mtuChanges => device.mtu;

  @override
  Stream<void> get dropped => _dropped.stream;

  @override
  Future<List<int>> readConfig() => _config.read();

  @override
  Future<List<int>> readRoster() => _roster.read();

  @override
  Future<void> writeConfig(Uint8List data) =>
      _config.write(data, withoutResponse: false);

  @override
  Future<void> close() async {
    _closing = true;
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    try {
      await device.disconnect();
    } catch (_) {}
    await _dropped.close();
  }
}
