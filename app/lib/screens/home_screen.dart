import 'package:flutter/material.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../ble/guide_link.dart';
import '../theme.dart';
import '../widgets/sos_banner.dart';
import 'log_screen.dart';
import 'map_screen.dart';
import 'setup_screen.dart';
import 'trek_screen.dart';

/// The tabs, in order. Setup comes first: until Start trek the app is where
/// everything is decided, and the trek itself is what follows from it.
enum HomeTab { setup, trek, map, log }

/// Which tab is showing. Global so any screen can send the leader to another
/// one ("set up and start" on an idle Trek tab), and so the trek starting or
/// ending can move them to the tab that now matters.
final homeTab = ValueNotifier<HomeTab>(HomeTab.setup);

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  bool? _wasRunning;
  bool _awake = false;

  @override
  void initState() {
    super.initState();
    final link = GuideLink.instance;
    // Joining a trek already under way lands on the trek, not on a locked
    // Setup screen.
    homeTab.value = link.trekRunning ? HomeTab.trek : HomeTab.setup;
    _wasRunning = link.snapshot == null ? null : link.trekRunning;
    link.addListener(_onLink);
  }

  @override
  void dispose() {
    GuideLink.instance.removeListener(_onLink);
    _keepAwake(false);
    super.dispose();
  }

  /// A leader watching the map should not have to keep tapping the screen to
  /// stop it sleeping -- but only while a trek is actually running, so the
  /// phone is not held awake all day in a rucksack.
  void _keepAwake(bool on) {
    if (_awake == on) return;
    _awake = on;
    // A phone without the plugin (or a test) must not take the app down.
    WakelockPlus.toggle(enable: on).catchError((_) {});
  }

  /// Start trek moves the leader to the Trek tab; End trek back to Setup.
  void _onLink() {
    final link = GuideLink.instance;
    if (link.snapshot == null) return;
    final running = link.trekRunning;
    _keepAwake(running && link.connected);
    if (_wasRunning == null) {
      if (running) homeTab.value = HomeTab.trek;
    } else if (running != _wasRunning) {
      homeTab.value = running ? HomeTab.trek : HomeTab.setup;
    }
    _wasRunning = running;
  }

  @override
  Widget build(BuildContext context) {
    final link = GuideLink.instance;

    return AnimatedBuilder(
      animation: Listenable.merge([link, homeTab]),
      builder: (context, _) {
        // An SOS outranks whatever tab the leader was reading, so it sits
        // above the pages rather than inside one of them.
        return Scaffold(
          body: SafeArea(
            child: Column(
              children: [
                const SosBanner(),
                const LostContactBanner(),
                if (link.simulated) const _SimBanner(),
                Expanded(
                  child: IndexedStack(
                    index: homeTab.value.index,
                    children: const [
                      SetupScreen(),
                      TrekScreen(),
                      MapScreen(),
                      LogScreen(),
                    ],
                  ),
                ),
              ],
            ),
          ),
          bottomNavigationBar: NavigationBar(
            selectedIndex: homeTab.value.index,
            onDestinationSelected: (i) => homeTab.value = HomeTab.values[i],
            destinations: [
              NavigationDestination(
                icon: Icon(
                  link.trekRunning ? Icons.lock_outline : Icons.tune_outlined,
                ),
                selectedIcon: Icon(link.trekRunning ? Icons.lock : Icons.tune),
                label: 'Setup',
              ),
              NavigationDestination(
                icon: Badge(
                  isLabelVisible: link.trekRunning,
                  smallSize: 8,
                  backgroundColor: TrekColors.trail,
                  child: const Icon(Icons.groups_outlined),
                ),
                selectedIcon: const Icon(Icons.groups),
                label: 'Trek',
              ),
              const NavigationDestination(
                icon: Icon(Icons.map_outlined),
                selectedIcon: Icon(Icons.map),
                label: 'Map',
              ),
              NavigationDestination(
                icon: Badge(
                  isLabelVisible: link.logStreaming,
                  smallSize: 8,
                  backgroundColor: TrekColors.trail,
                  child: const Icon(Icons.description_outlined),
                ),
                selectedIcon: const Icon(Icons.description),
                label: 'Log',
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Always visible while simulated, on every tab. Nobody -- the leader, or a
/// reviewer watching over their shoulder -- should mistake simulated hikers
/// for real ones.
class _SimBanner extends StatelessWidget {
  const _SimBanner();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      color: TrekColors.guide.withValues(alpha: 0.16),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: const Row(
        children: [
          Icon(Icons.science_outlined, size: 15, color: TrekColors.guide),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              'Simulated Guide and nodes -- no hardware connected',
              style: TextStyle(
                fontSize: 12,
                color: TrekColors.guide,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
