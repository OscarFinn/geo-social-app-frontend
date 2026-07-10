import 'dart:typed_data';
import 'codec_error.dart';

class ByteReader {
  ByteReader(this._data) : _view = ByteData.sublistView(_data);

  final Uint8List _data;
  final ByteData _view;
  int _offset = 0;

  int get position => _offset;

  void _ensure(int n) {
    if (_offset + n > _data.length) {
      throw MapCodecException('unexpected end of buffer', _offset);
    }
  }

  int readU8() {
    _ensure(1);
    final v = _view.getUint8(_offset);
    _offset += 1;
    return v;
  }

  int readI16() {
    _ensure(2);
    final v = _view.getInt16(_offset, Endian.little);
    _offset += 2;
    return v;
  }

  int readU32() {
    _ensure(4);
    final v = _view.getUint32(_offset, Endian.little);
    _offset += 4;
    return v;
  }

  int readI32() {
    _ensure(4);
    final v = _view.getInt32(_offset, Endian.little);
    _offset += 4;
    return v;
  }

  int readI64() {
    _ensure(8);
    final v = _view.getInt64(_offset, Endian.little);
    _offset += 8;
    return v;
  }

  int readU64() {
    _ensure(8);
    final v = _view.getUint64(_offset, Endian.little);
    _offset += 8;
    return v;
  }

  double readF64() {
    _ensure(8);
    final v = _view.getFloat64(_offset, Endian.little);
    _offset += 8;
    return v;
  }

  static const _hex = '0123456789abcdef';

  String readUuid() {
    final b = readBytes(16);
    final sb = StringBuffer();
    for (var i = 0; i < 16; i++) {
      if (i == 4 || i == 6 || i == 8 || i == 10) sb.write('-');
      sb.write(_hex[b[i] >> 4]);
      sb.write(_hex[b[i] & 0xf]);
    }
    return sb.toString();
  }

  Uint8List readBytes(int length) {
    _ensure(length);
    final v = Uint8List.sublistView(_data, _offset, _offset + length);
    _offset += length;
    return v;
  }

  void skip(int length) {
    _offset += length;
  }
}
