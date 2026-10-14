import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// The phone's copies of trek logs already downloaded from the Guide.
///
/// A finished trek never changes on the card, so once it has been pulled over
/// Bluetooth there is no reason to wait for it again: reopening its summary is
/// instant. A copy is only trusted when its size matches what the Guide lists,
/// which also catches the card having been cleared and the numbers reused.
///
/// Every call swallows file errors -- a cache that fails is just a slower
/// download, never a broken screen.
class LogCache {
  /// Separates the simulator's treks from a real Guide's, whose numbers
  /// overlap. Set when a Guide is attached.
  static String scope = 'guide';

  static Future<Directory?> _dir() async {
    try {
      final docs = await getApplicationDocumentsDirectory();
      final d = Directory('${docs.path}/logs/$scope');
      await d.create(recursive: true);
      return d;
    } catch (_) {
      return null;
    }
  }

  static String _name(int trekNo) => 'trek_$trekNo.csv';

  static Future<String?> read(int trekNo, int expectedBytes) async {
    try {
      final d = await _dir();
      if (d == null) return null;
      final f = File('${d.path}/${_name(trekNo)}');
      if (!await f.exists() || await f.length() != expectedBytes) return null;
      return await f.readAsString();
    } catch (_) {
      return null;
    }
  }

  static Future<void> write(int trekNo, String csv) async {
    try {
      final d = await _dir();
      if (d == null) return;
      await File('${d.path}/${_name(trekNo)}').writeAsString(csv);
    } catch (_) {}
  }

  /// One trek, or with null every copy for this Guide.
  static Future<void> remove(int? trekNo) async {
    try {
      final d = await _dir();
      if (d == null) return;
      if (trekNo == null) {
        await d.delete(recursive: true);
      } else {
        final f = File('${d.path}/${_name(trekNo)}');
        if (await f.exists()) await f.delete();
      }
    } catch (_) {}
  }
}

/// "812 B", "46 KB", "1.2 MB".
String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).round()} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}
