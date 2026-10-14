import 'package:xml/xml.dart';

import '../geo/geo.dart';

class GpxException implements Exception {
  GpxException(this.message);

  final String message;

  @override
  String toString() => message;
}

class GpxTrack {
  const GpxTrack({
    required this.name,
    required this.points,
    required this.notes,
    this.description,
    this.author,
  });

  final String? name;
  final List<GeoPoint> points;

  /// `metadata/desc`, if the file has one.
  final String? description;

  /// Who holds the rights to the geometry (`metadata/copyright@author`).
  /// Shown with the trail: OpenStreetMap data must be credited.
  final String? author;

  /// Things the leader should know about how the file was read -- several
  /// tracks merged, points thrown away -- rather than things that stopped it.
  final List<String> notes;
}

/// Reads the path out of a GPX 1.0 / 1.1 file.
///
/// Takes the first track (`trk/trkseg/trkpt`), or failing that the first
/// route (`rte/rtept`). Waypoints (`wpt`) are deliberately ignored: they are
/// points of interest in no particular order, and joining them up would draw a
/// trail nobody walked.
GpxTrack parseGpx(String source) {
  final XmlDocument doc;
  try {
    doc = XmlDocument.parse(source);
  } on XmlException catch (e) {
    throw GpxException('Not a valid GPX file: ${e.message}');
  }

  final root = doc.rootElement;
  if (root.localName != 'gpx') {
    throw GpxException('Not a GPX file (root element is <${root.localName}>)');
  }

  final notes = <String>[];
  final points = <GeoPoint>[];
  String? name;

  final tracks = root.findElements('trk', namespaceUri: '*').toList();
  final routes = root.findElements('rte', namespaceUri: '*').toList();

  if (tracks.isNotEmpty) {
    final trk = tracks.first;
    name = _childText(trk, 'name');
    if (tracks.length > 1) {
      notes.add('File has ${tracks.length} tracks; using the first.');
    }
    final segs = trk.findElements('trkseg', namespaceUri: '*').toList();
    if (segs.length > 1) {
      // A new segment usually means the recording paused. For a trail
      // outline, joining them is what the leader expects.
      notes.add('Joined ${segs.length} track segments into one line.');
    }
    for (final seg in segs) {
      _collect(seg.findElements('trkpt', namespaceUri: '*'), points, notes);
    }
  } else if (routes.isNotEmpty) {
    final rte = routes.first;
    name = _childText(rte, 'name');
    if (routes.length > 1) {
      notes.add('File has ${routes.length} routes; using the first.');
    }
    _collect(rte.findElements('rtept', namespaceUri: '*'), points, notes);
  } else if (root.findElements('wpt', namespaceUri: '*').isNotEmpty) {
    throw GpxException(
      'This file only has waypoints, not a track or route, so there is no '
      'path to follow.',
    );
  } else {
    throw GpxException('No track or route found in this file.');
  }

  final meta = root.getElement('metadata', namespaceUri: '*');
  name ??= _childText(meta, 'name');
  final author = meta
      ?.getElement('copyright', namespaceUri: '*')
      ?.getAttribute('author');

  if (points.length < 2) {
    throw GpxException(
      'The track has ${points.length} usable points; a trail needs 2.',
    );
  }
  return GpxTrack(
    name: name,
    points: points,
    notes: notes,
    description: _childText(meta, 'desc'),
    author: (author == null || author.trim().isEmpty) ? null : author.trim(),
  );
}

void _collect(
  Iterable<XmlElement> elements,
  List<GeoPoint> out,
  List<String> notes,
) {
  var dropped = 0;
  for (final e in elements) {
    final lat = double.tryParse(e.getAttribute('lat') ?? '');
    final lon = double.tryParse(e.getAttribute('lon') ?? '');
    if (lat == null || lon == null || lat.abs() > 90 || lon.abs() > 180) {
      dropped++;
      continue;
    }
    out.add(GeoPoint(lat, lon));
  }
  if (dropped > 0) notes.add('Skipped $dropped points with bad coordinates.');
}

String? _childText(XmlElement? parent, String name) {
  final t = parent?.getElement(name, namespaceUri: '*')?.innerText.trim();
  return (t == null || t.isEmpty) ? null : t;
}

/// Writes a minimal GPX 1.1 track. Used to round-trip in tests and to let the
/// leader export a trail exactly as the nodes will see it.
String writeGpx(String name, List<GeoPoint> points) {
  final b = XmlBuilder();
  b.processing('xml', 'version="1.0" encoding="UTF-8"');
  b.element(
    'gpx',
    attributes: {
      'version': '1.1',
      'creator': 'DishaDoot',
      'xmlns': 'http://www.topografix.com/GPX/1/1',
    },
    nest: () {
      b.element(
        'trk',
        nest: () {
          b.element('name', nest: name);
          b.element(
            'trkseg',
            nest: () {
              for (final p in points) {
                b.element(
                  'trkpt',
                  attributes: {
                    'lat': p.lat.toStringAsFixed(7),
                    'lon': p.lon.toStringAsFixed(7),
                  },
                );
              }
            },
          );
        },
      );
    },
  );
  return b.buildDocument().toXmlString(pretty: true);
}
