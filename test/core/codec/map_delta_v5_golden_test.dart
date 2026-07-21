import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/codec/wire_types.dart';
import 'package:geo_social/core/codec/map_payload_decoder.dart';

import '../../support/codec_fixtures.dart';

void main() {
  for (final name in listCodecFixtureNames().where(
    (n) => n.startsWith('delta_v5_'),
  )) {
    test('decodeMapDelta matches golden fixture $name', () {
      final fixture = loadCodecFixture(name);
      final payload = decodeMapDelta(fixture.bytes);

      expect(payload.header.version, fixture.version);
      expect(payload.header.baseLat, fixture.header.baseLat);
      expect(payload.header.baseLng, fixture.header.baseLng);
      expect(payload.header.baseTime, fixture.header.baseTime);
      expect(payload.header.latScale, fixture.header.latScale);
      expect(payload.header.lngScale, fixture.header.lngScale);

      final nearRows = List<NearPointRow>.generate(
        payload.near.ids.length,
        (i) => NearPointRow.fromColumns(payload.near, i),
      );
      expectNearPointsEqual(nearRows, fixture.nearPoints!);

      expectFarCellsEqual(payload.far, fixture.farCells);
      expect(payload.removedPoints, fixture.removedPoints);
      expect(payload.removedCells, fixture.removedCells);
    });
  }
}
