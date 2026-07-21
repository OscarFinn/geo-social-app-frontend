import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/codec/byte_reader.dart';
import 'package:geo_social/core/codec/codec_error.dart';

void main() {
  group('ByteReader integer and float reads', () {
    test('readU8 reads unsigned bytes in sequence', () {
      final r = ByteReader(Uint8List.fromList([0x00, 0x7f, 0xff]));
      expect(r.readU8(), 0x00);
      expect(r.readU8(), 0x7f);
      expect(r.readU8(), 0xff);
    });

    test('readI16 reads little-endian signed 16-bit values', () {
      // -1 as i16 little-endian, then 300 as i16 little-endian.
      final r = ByteReader(Uint8List.fromList([0xff, 0xff, 0x2c, 0x01]));
      expect(r.readI16(), -1);
      expect(r.readI16(), 300);
    });

    test('readU32 reads little-endian unsigned 32-bit values', () {
      final r = ByteReader(Uint8List.fromList([0x01, 0x00, 0x00, 0x00]));
      expect(r.readU32(), 1);
    });

    test('readI32 reads little-endian signed 32-bit values', () {
      final r = ByteReader(Uint8List.fromList([0xff, 0xff, 0xff, 0xff]));
      expect(r.readI32(), -1);
    });

    test('readI64 reads little-endian signed 64-bit values', () {
      final bytes = ByteData(8)..setInt64(0, -123456789, Endian.little);
      final r = ByteReader(bytes.buffer.asUint8List());
      expect(r.readI64(), -123456789);
    });

    test('readU64 reads little-endian unsigned 64-bit values', () {
      final bytes = ByteData(8)..setUint64(0, 0x89283082803ffff, Endian.little);
      final r = ByteReader(bytes.buffer.asUint8List());
      expect(r.readU64(), 0x89283082803ffff);
    });

    test('readF64 reads little-endian doubles', () {
      final bytes = ByteData(8)..setFloat64(0, -33.8688, Endian.little);
      final r = ByteReader(bytes.buffer.asUint8List());
      expect(r.readF64(), -33.8688);
    });
  });

  group('ByteReader.readUuid', () {
    test('formats 16 bytes as a standard 8-4-4-4-12 dashed UUID', () {
      final bytes = Uint8List.fromList([
        0x00, 0x00, 0x00, 0x00, // time_low
        0x00, 0x00, // time_mid
        0x00, 0x00, // time_hi_and_version
        0x00, 0x00, // clock_seq
        0x00, 0x00, 0x00, 0x00, 0x00, 0x01, // node
      ]);
      final r = ByteReader(bytes);
      expect(r.readUuid(), '00000000-0000-0000-0000-000000000001');
    });

    test('preserves byte order across all five groups', () {
      final bytes = Uint8List.fromList([
        0x01,
        0x02,
        0x03,
        0x04,
        0x05,
        0x06,
        0x07,
        0x08,
        0x09,
        0x0a,
        0x0b,
        0x0c,
        0x0d,
        0x0e,
        0x0f,
        0x10,
      ]);
      final r = ByteReader(bytes);
      expect(r.readUuid(), '01020304-0506-0708-090a-0b0c0d0e0f10');
    });

    test('advances the cursor by exactly 16 bytes', () {
      final bytes = Uint8List(20);
      final r = ByteReader(bytes);
      r.readUuid();
      expect(r.position, 16);
    });
  });

  group('ByteReader.readBytes and skip', () {
    test('readBytes returns a view of the requested length and advances', () {
      final r = ByteReader(Uint8List.fromList([1, 2, 3, 4, 5]));
      expect(r.readBytes(3), [1, 2, 3]);
      expect(r.position, 3);
      expect(r.readBytes(2), [4, 5]);
    });

    test('skip advances the cursor without reading', () {
      final r = ByteReader(Uint8List.fromList([1, 2, 3, 4, 5]));
      r.skip(2);
      expect(r.position, 2);
      expect(r.readU8(), 3);
    });
  });

  group('ByteReader bounds checking', () {
    test('readU8 past the end throws MapCodecException', () {
      final r = ByteReader(Uint8List(0));
      expect(() => r.readU8(), throwsA(isA<MapCodecException>()));
    });

    test('readU32 that would overrun the buffer throws', () {
      final r = ByteReader(Uint8List.fromList([1, 2, 3]));
      expect(() => r.readU32(), throwsA(isA<MapCodecException>()));
    });

    test('readUuid that would overrun the buffer throws', () {
      final r = ByteReader(Uint8List(10));
      expect(() => r.readUuid(), throwsA(isA<MapCodecException>()));
    });

    test('readBytes past the end throws', () {
      final r = ByteReader(Uint8List(2));
      expect(() => r.readBytes(5), throwsA(isA<MapCodecException>()));
    });
  });
}
