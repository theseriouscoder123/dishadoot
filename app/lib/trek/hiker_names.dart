import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../ble/protocol.dart';

/// Who is carrying which node, kept on the phone only.
///
/// The mesh never needs a hiker's name -- ids are what travel over the air --
/// and keeping names off the Guide means a lost node gives away nothing about
/// who carried it. The leader types them in at check-in; they persist between
/// treks because the same people tend to keep the same box.
class HikerNames extends ChangeNotifier {
  HikerNames._();
  static final HikerNames instance = HikerNames._();

  static const _maxLen = 24;

  final Map<int, String> _names = {};
  bool _loaded = false;

  String? nameFor(int id) => _names[id];

  Future<File?> _file() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      return File('${dir.path}/hikers.json');
    } catch (_) {
      return null; // no documents directory (tests): names live in memory only
    }
  }

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    final f = await _file();
    if (f == null || !await f.exists()) return;
    try {
      final data = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      for (final e in data.entries) {
        final id = int.tryParse(e.key);
        if (id != null && e.value is String) _names[id] = e.value as String;
      }
      notifyListeners();
    } catch (_) {
      // A corrupt file costs the leader their names, not the app.
    }
  }

  Future<void> set(int id, String name) async {
    final clean = name.trim();
    final trimmed = clean.length > _maxLen
        ? clean.substring(0, _maxLen)
        : clean;
    if (trimmed.isEmpty) {
      if (_names.remove(id) == null) return;
    } else {
      if (_names[id] == trimmed) return;
      _names[id] = trimmed;
    }
    notifyListeners();
    final f = await _file();
    if (f == null) return;
    try {
      await f.writeAsString(
        jsonEncode({for (final e in _names.entries) '${e.key}': e.value}),
      );
    } catch (_) {}
  }

  /// "Node 3 · Priya", or "Node 3" before anyone has been named. The id stays
  /// in front: it is what is printed on the box the hiker is holding.
  String label(int id) {
    final base = id == GuideBle.guideId
        ? 'Guide'
        : 'Node ${id.toRadixString(16).toUpperCase()}';
    final name = _names[id];
    return name == null ? base : '$base · $name';
  }

  /// The name alone where space is tight (map dots), else the id.
  String short(int id) =>
      _names[id] ??
      (id == GuideBle.guideId ? 'Guide' : id.toRadixString(16).toUpperCase());
}

/// Display labels for the roster, with the hiker's name when one is set.
extension NodeDisplay on NodeStatus {
  String get display => HikerNames.instance.label(id);
}
