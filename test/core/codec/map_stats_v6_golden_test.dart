import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/codec/map_payload_decoder.dart';

import '../../support/codec_fixtures.dart';

void main() {
  for (final name in listCodecFixtureNames().where(
    (n) => n.startsWith('stats_v6_'),
  )) {
    test('decodeMapStats matches golden fixture $name', () {
      final fixture = loadCodecFixture(name);
      final payload = decodeMapStats(fixture.bytes);

      expect(payload.baseTime, fixture.baseTime);
      expectPointStatsEqual(payload.pointStats, fixture.pointStats);
      expectFarCellsEqual(payload.far, fixture.farCells);
      expect(payload.removedCells, fixture.removedCells);
    });
  }
}
