import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../ble/guide_link.dart';
import '../theme.dart';
import '../widgets/brand.dart';

class ConnectScreen extends StatelessWidget {
  const ConnectScreen({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: GuideLink.instance,
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final link = GuideLink.instance;
    final busy =
        link.state == LinkState.scanning || link.state == LinkState.connecting;

    return Scaffold(
      body: SafeArea(
        // Scrollable so the lockup can be full size without the buttons
        // falling off the bottom of a short phone.
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 32, 24, 24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Center(child: BrandLockup()),
              const SizedBox(height: 18),
              const Text(
                'Offline mesh safety for hiking groups',
                textAlign: TextAlign.center,
                style: TextStyle(color: TrekColors.textDim),
              ),
              const SizedBox(height: 40),
              if (busy) ...[
                const LinearProgressIndicator(minHeight: 3),
                const SizedBox(height: 16),
              ],
              Text(
                link.status,
                textAlign: TextAlign.center,
                style: const TextStyle(color: TrekColors.textDim, height: 1.4),
              ),
              if (link.error != null) ...[
                const SizedBox(height: 12),
                Text(
                  link.error!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: TrekColors.sos, fontSize: 13),
                ),
              ],
              const SizedBox(height: 32),
              FilledButton.icon(
                onPressed: busy ? null : link.connect,
                icon: const Icon(Icons.bluetooth_searching),
                label: Text(busy ? 'Searching...' : 'Connect to Guide'),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: busy ? null : link.startSimulator,
                icon: const Icon(Icons.science_outlined, size: 20),
                label: const Text('Run the simulator instead'),
              ),
              const SizedBox(height: 24),
              _AdapterLine(state: link.adapter),
              const SizedBox(height: 16),
              const Text(
                'The Guide node must be powered and advertising. Its display '
                'shows "BLE adv" until a phone links to it.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: TrekColors.stale,
                  fontSize: 12,
                  height: 1.5,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The radio's own state, always on screen. Without it, "nothing happened"
/// after pressing Connect is indistinguishable from a crash.
class _AdapterLine extends StatelessWidget {
  const _AdapterLine({required this.state});

  final BluetoothAdapterState state;

  @override
  Widget build(BuildContext context) {
    final (label, colour) = switch (state) {
      BluetoothAdapterState.on => ('Bluetooth on', TrekColors.trail),
      BluetoothAdapterState.off => ('Bluetooth off', TrekColors.drift),
      BluetoothAdapterState.turningOn => (
        'Bluetooth starting',
        TrekColors.drift,
      ),
      BluetoothAdapterState.turningOff => (
        'Bluetooth stopping',
        TrekColors.drift,
      ),
      BluetoothAdapterState.unauthorized => (
        'Bluetooth permission not granted',
        TrekColors.sos,
      ),
      BluetoothAdapterState.unavailable => (
        'No Bluetooth radio',
        TrekColors.sos,
      ),
      _ => ('Checking Bluetooth...', TrekColors.stale),
    };

    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(shape: BoxShape.circle, color: colour),
        ),
        const SizedBox(width: 8),
        Text(label, style: TextStyle(color: colour, fontSize: 12)),
      ],
    );
  }
}
