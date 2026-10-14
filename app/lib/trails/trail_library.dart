import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'gpx.dart';
import 'trail_def.dart';

/// Every trail the phone knows about: the bundled ones, plus any GPX the
/// leader has imported. Imports are kept as the original GPX file, not the
/// simplified result, so a better simplifier later can reprocess them.
class TrailLibrary extends ChangeNotifier {
  TrailLibrary._();
  static final TrailLibrary instance = TrailLibrary._();

  /// Bundled trails. `exact` ones mirror the firmware's compiled-in trails
  /// point for point, and must not be simplified or their ids stop matching.
  ///
  /// The real trails come from OpenStreetMap hiking-route relations and are
  /// simplified like any import. The synthetic recording stays in assets for
  /// the tests but is not offered to the leader.
  static const _bundled = [
    (file: 'sinhagad.gpx', exact: false),
    (file: 'torna_fort.gpx', exact: false),
    (file: 'visapur_fort.gpx', exact: false),
    (file: 'ridge_line.gpx', exact: true),
    (file: 'valley_loop.gpx', exact: true),
    (file: 'switchback.gpx', exact: true),
  ];

  final List<TrailDef> _trails = [];
  bool loaded = false;
  String? error;

  List<TrailDef> get trails => List.unmodifiable(_trails);

  /// The trails the firmware has compiled in, in firmware index order. The
  /// simulator uses these as its "firmware".
  List<TrailDef> get compiledMirrors => _trails
      .where((t) => t.source == TrailSource.bundled && t.toleranceM == 0)
      .toList();

  TrailDef? byId(int? id) {
    if (id == null) return null;
    for (final t in _trails) {
      if (t.id == id) return t;
    }
    return null;
  }

  TrailDef? byName(String name) {
    for (final t in _trails) {
      if (t.name == name) return t;
    }
    return null;
  }

  Future<Directory> _importDir() async {
    final base = await getApplicationDocumentsDirectory();
    return Directory('${base.path}/trails')..createSync(recursive: true);
  }

  Future<void> load() async {
    if (loaded) return;
    _trails.clear();

    for (final b in _bundled) {
      try {
        final gpx = await rootBundle.loadString('assets/trails/${b.file}');
        _trails.add(
          TrailDef.fromGpx(
            gpx,
            fileName: b.file,
            source: TrailSource.bundled,
            exact: b.exact,
          ),
        );
      } catch (e) {
        error = 'Bundled trail ${b.file} failed to load: $e';
      }
    }

    try {
      final dir = await _importDir();
      final files =
          dir
              .listSync()
              .whereType<File>()
              .where((f) => f.path.toLowerCase().endsWith('.gpx'))
              .toList()
            ..sort((a, b) => a.path.compareTo(b.path));
      for (final f in files) {
        try {
          _trails.add(
            TrailDef.fromGpx(
              await f.readAsString(),
              fileName: f.path,
              source: TrailSource.imported,
            ),
          );
        } catch (_) {
          // A file that parsed once and not now is left on disk for the leader
          // to look at, rather than silently deleted.
        }
      }
    } catch (_) {
      // No documents directory (tests): bundled trails are still usable.
    }

    loaded = true;
    notifyListeners();
  }

  /// Opens the system file picker. Returns the imported trail, or null if the
  /// leader cancelled. Throws [GpxException] with a readable reason when the
  /// file cannot be used.
  Future<TrailDef?> importFromPicker() async {
    // FileType.any: Android rarely knows the GPX MIME type, so filtering by it
    // hides the very files the leader is looking for.
    final picked = await FilePicker.pickFiles(dialogTitle: 'Choose a GPX file');
    if (picked.isEmpty) return null;
    final file = picked.first;
    if (!file.name.toLowerCase().endsWith('.gpx')) {
      throw GpxException('"${file.name}" is not a .gpx file.');
    }
    final source = await file.xFile.readAsString();

    // Parse before saving, so a bad file never lands in the library.
    final def = TrailDef.fromGpx(
      source,
      fileName: file.name,
      source: TrailSource.imported,
    );

    final existing = byId(def.id);
    if (existing != null) {
      throw GpxException(
        'This trail is already in the library as "${existing.name}".',
      );
    }

    // Stored under its own name, because a GPX without a <name> is named after
    // its file -- a timestamp prefix here would end up on screen.
    final dir = await _importDir();
    final safe = file.name.replaceAll(RegExp(r'[^A-Za-z0-9._ -]'), '_');
    final dot = safe.toLowerCase().lastIndexOf('.gpx');
    final stem = dot > 0 ? safe.substring(0, dot) : safe;
    var saved = File('${dir.path}/$stem.gpx');
    for (var n = 2; saved.existsSync(); n++) {
      saved = File('${dir.path}/$stem ($n).gpx');
    }
    await saved.writeAsString(source);

    final stored = TrailDef.fromGpx(
      source,
      fileName: saved.path,
      source: TrailSource.imported,
    );
    _trails.add(stored);
    notifyListeners();
    return stored;
  }

  Future<void> remove(TrailDef t) async {
    if (t.source != TrailSource.imported) return;
    try {
      await File(t.fileName).delete();
    } catch (_) {}
    _trails.remove(t);
    notifyListeners();
  }
}
