import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/patina_render/patina_style_width_rewrite.dart'
    show kPatinaWidthLayerIds;
import 'package:geo_social/core/engines/patina_render/patina_transform.dart';
import 'package:geo_social/features/map/patina_style_palette.dart';

/// A trimmed style covering every paint-colour shape the loader must
/// handle, plus a deliberately omitted layer (Cemetery) and a deliberately
/// unparseable one (Pier, `rgb()` is unsupported) to exercise fallback.
Map<String, dynamic> _fixtureStyleJson() => {
  'layers': [
    {
      'id': 'Background',
      'type': 'background',
      'paint': {'background-color': 'hsl(27,76%,79%)'},
    },
    {
      'id': 'Grass',
      'type': 'fill',
      'paint': {'fill-color': 'hsl(82,46%,64%)'},
    },
    {
      'id': 'Wood',
      'type': 'fill',
      'paint': {'fill-color': 'hsla(95,40%,45%,0.9)'},
    },
    {
      'id': 'Water',
      'type': 'fill',
      'paint': {
        'fill-color': [
          'interpolate',
          ['linear'],
          ['zoom'],
          0,
          'hsl(205,60%,90%)',
          14,
          'hsl(205,56%,74%)',
        ],
      },
    },
    {
      'id': 'River',
      'type': 'line',
      'paint': {
        'line-color': {
          'stops': [
            [8, 'hsl(205,50%,80%)'],
            [14, 'hsl(205,56%,74%)'],
          ],
        },
        'line-width': [
          'interpolate',
          ['linear'],
          ['zoom'],
          12,
          1,
          20,
          3,
        ],
      },
    },
    {
      'id': 'Bridge',
      'type': 'fill',
      'paint': {'fill-color': '#f2c5a1'},
    },
    {
      'id': 'Road network',
      'type': 'line',
      'paint': {
        'line-color': 'hsl(15,89%,71%)',
        'line-width': [
          'interpolate',
          ['linear', 1],
          ['zoom'],
          10,
          [
            'match',
            ['get', 'class'],
            'motorway',
            2,
            1,
          ],
        ],
      },
    },
    {
      'id': 'Railway',
      'type': 'line',
      'paint': {
        'line-color': 'hsl(13,89%,70%)',
        'line-width': {
          'stops': [
            [13, 0.85],
            [17, 2],
          ],
        },
      },
    },
    {
      'id': 'Building',
      'type': 'fill',
      'paint': {'fill-color': 'hsl(16,94%,74%)'},
    },
    {
      'id': 'Path minor',
      'type': 'line',
      'paint': {
        'line-color': 'hsl(15,85%,72%)',
        'line-width': {
          'stops': [
            [14, 2],
            [17, 4],
          ],
        },
      },
    },
    {
      'id': 'Path',
      'type': 'line',
      'paint': {
        'line-color': 'hsl(15,85%,72%)',
        'line-width': [
          'interpolate',
          ['exponential', 1],
          ['zoom'],
          14,
          0,
          16,
          3,
        ],
      },
    },
    {
      'id': 'Pier',
      'type': 'fill',
      'paint': {'fill-color': 'rgb(244,146,124)'},
    },
    // Cemetery is deliberately absent — exercises the missing-layer fallback.
  ],
};

class _JsonAdapter implements HttpClientAdapter {
  _JsonAdapter(this.body, {this.statusCode = 200});
  final String body;
  final int statusCode;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromString(
    body,
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['application/json'],
    },
  );

  @override
  void close({bool force = false}) {}
}

void main() {
  group('parseStylePalette', () {
    final palette = parseStylePalette(_fixtureStyleJson());

    test('plain hsl() string', () {
      expect(palette['grass'], const Color(0xFFAECD79));
    });

    test('hsla() string — alpha is ignored', () {
      expect(palette['wood'], const Color(0xFF6BA145));
    });

    test('#rrggbb hex string', () {
      expect(palette['bridge'], const Color(0xFFF2C5A1));
    });

    test('background-color on the background layer', () {
      expect(palette['background'], const Color(0xFFF2C5A1));
    });

    test('interpolate expression takes the last stop', () {
      expect(palette['water'], const Color(0xFF98C3E2));
    });

    test('legacy {stops: [...]} object takes the last stop', () {
      expect(palette['river'], const Color(0xFF98C3E2));
    });

    test('Road network fans one colour out to all seven road classes', () {
      const expected = Color(0xFFF79473);
      for (final cls in [
        'motorway',
        'trunk',
        'primary',
        'secondary',
        'tertiary',
        'minor',
        'service',
      ]) {
        expect(palette[cls], expected, reason: cls);
      }
    });

    test('Railway and Building map to their own classes', () {
      expect(palette['rail'], const Color(0xFFF78C6E));
      expect(palette['building'], const Color(0xFFFBA07E));
    });

    test('Path minor / Path map to path_pedestrian / path', () {
      expect(palette['path_pedestrian'], const Color(0xFFF4997B));
      expect(palette['path'], const Color(0xFFF4997B));
    });

    test('a layer missing from the style falls back to the default', () {
      expect(palette['cemetery'], kDefaultBaseColors['cemetery']);
    });

    test('an unparseable colour falls back to the default', () {
      expect(palette['pier'], kDefaultBaseColors['pier']);
    });

    test('every base-colour class is present', () {
      expect(palette.keys.toSet(), kBaseColorClasses.toSet());
    });
  });

  test('parseStylePalette never throws on a garbage document', () {
    expect(() => parseStylePalette({'layers': 'not a list'}), returnsNormally);
    expect(() => parseStylePalette({}), returnsNormally);
    expect(parseStylePalette({'layers': 'not a list'}), kDefaultBaseColors);
  });

  group('parseStyleLineWidths', () {
    final widths = parseStyleLineWidths(_fixtureStyleJson());

    test('every kPatinaWidthLayerIds layer carries its own raw width JSON, '
        'untouched', () {
      expect(widths['River'], [
        'interpolate',
        ['linear'],
        ['zoom'],
        12,
        1,
        20,
        3,
      ]);
      expect(widths['Road network'], [
        'interpolate',
        ['linear', 1],
        ['zoom'],
        10,
        [
          'match',
          ['get', 'class'],
          'motorway',
          2,
          1,
        ],
      ]);
      expect(widths['Railway'], {
        'stops': [
          [13, 0.85],
          [17, 2],
        ],
      });
      expect(widths['Path minor'], {
        'stops': [
          [14, 2],
          [17, 4],
        ],
      });
      expect(widths['Path'], [
        'interpolate',
        ['exponential', 1],
        ['zoom'],
        14,
        0,
        16,
        3,
      ]);
    });

    test('carries only kPatinaWidthLayerIds layers — a colour-only layer '
        'never appears even if it has its own paint map', () {
      expect(widths.keys.toSet(), kPatinaWidthLayerIds);
    });

    test('never throws on a garbage document', () {
      expect(
        () => parseStyleLineWidths({'layers': 'not a list'}),
        returnsNormally,
      );
      expect(parseStyleLineWidths({'layers': 'not a list'}), isEmpty);
      expect(parseStyleLineWidths({}), isEmpty);
    });
  });

  group('fetchStylePalette', () {
    test('a successful fetch returns the parsed palette', () async {
      final dio = Dio()
        ..httpClientAdapter = _JsonAdapter(jsonEncode(_fixtureStyleJson()));

      final palette = await fetchStylePalette(
        dio: dio,
        styleUrl: 'https://example.test/style.json',
      );

      expect(palette['grass'], const Color(0xFFAECD79));
      expect(palette['cemetery'], kDefaultBaseColors['cemetery']);
    });

    test(
      'a failed fetch (bad status) returns the fallback, never throws',
      () async {
        final dio = Dio()
          ..httpClientAdapter = _JsonAdapter('', statusCode: 500);

        final palette = await fetchStylePalette(
          dio: dio,
          styleUrl: 'https://example.test/style.json',
        );

        expect(palette, kDefaultBaseColors);
      },
    );

    test('a malformed JSON body returns the fallback, never throws', () async {
      final dio = Dio()..httpClientAdapter = _JsonAdapter('not json');

      final palette = await fetchStylePalette(
        dio: dio,
        styleUrl: 'https://example.test/style.json',
      );

      expect(palette, kDefaultBaseColors);
    });
  });
}
