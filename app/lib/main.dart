import 'package:flutter/material.dart';

import 'ble/guide_link.dart';
import 'screens/connect_screen.dart';
import 'screens/home_screen.dart';
import 'theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // Start listening to the Bluetooth adapter before any screen asks about it.
  GuideLink.instance.init();
  runApp(const DishaDootApp());
}

class DishaDootApp extends StatelessWidget {
  const DishaDootApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'DishaDoot',
      debugShowCheckedModeBanner: false,
      theme: buildTrekTheme(),
      home: const _Gate(),
    );
  }
}

/// One decision, in one place: linked to the Guide or not.
class _Gate extends StatelessWidget {
  const _Gate();

  @override
  Widget build(BuildContext context) {
    final link = GuideLink.instance;
    return AnimatedBuilder(
      animation: link,
      builder: (context, _) =>
          link.connected ? const HomeScreen() : const ConnectScreen(),
    );
  }
}
