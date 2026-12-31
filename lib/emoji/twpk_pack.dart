import 'dart:convert';
import 'dart:typed_data';

class TwpkEntry {
  const TwpkEntry({required this.offset, required this.length});
  final int offset;
  final int length;
}

/// Zero-dependency reader for `TWPK v1` offline binary asset packs.
///
/// Format:
/// - `[0..3]`   Magic ASCII `'TWPK'`
/// - `[4..7]`   Version uint32 LE (`1`)
/// - `[8..11]`  Entry count uint32 LE
/// - Index table (`count` records):
///   - `keyLen` uint16 LE
///   - `key` UTF-8 bytes
///   - `offset` uint32 LE (relative to start of data section)
///   - `length` uint32 LE
/// - Data section: concatenated raw payload bytes (PNG / SVG)
class TwpkPack {
  TwpkPack._(this._raw, this._dataOffset, this._entries);

  static const int _magicT = 0x54;
  static const int _magicW = 0x57;
  static const int _magicP = 0x50;
  static const int _magicK = 0x4B;

  final Uint8List _raw;
  final int _dataOffset;
  final Map<String, TwpkEntry> _entries;

  factory TwpkPack.fromBytes(Uint8List bytes) {
    if (bytes.length < 12) {
      throw const FormatException('TWPK pack truncated: header < 12 bytes');
    }
    if (bytes[0] != _magicT ||
        bytes[1] != _magicW ||
        bytes[2] != _magicP ||
        bytes[3] != _magicK) {
      throw const FormatException('TWPK pack invalid magic header');
    }
    final bd = ByteData.sublistView(bytes);
    final version = bd.getUint32(4, Endian.little);
    if (version != 1) {
      throw FormatException('Unsupported TWPK version: $version');
    }
    final count = bd.getUint32(8, Endian.little);
    var cursor = 12;
    final entries = <String, TwpkEntry>{};

    for (var i = 0; i < count; i++) {
      if (cursor + 2 > bytes.length) {
        throw const FormatException('TWPK index truncated at key length');
      }
      final keyLen = bd.getUint16(cursor, Endian.little);
      cursor += 2;
      if (cursor + keyLen + 8 > bytes.length) {
        throw const FormatException('TWPK index truncated at entry record');
      }
      final key = utf8.decode(
        Uint8List.sublistView(bytes, cursor, cursor + keyLen),
      );
      cursor += keyLen;
      final offset = bd.getUint32(cursor, Endian.little);
      final length = bd.getUint32(cursor + 4, Endian.little);
      cursor += 8;
      entries[key] = TwpkEntry(offset: offset, length: length);
    }

    return TwpkPack._(bytes, cursor, entries);
  }

  int get length => _entries.length;
  int get totalBytes => _raw.length;
  Iterable<String> get keys => _entries.keys;

  bool contains(String key) => _entries.containsKey(key);

  /// Returns a zero-copy view of the asset bytes, or `null` if missing.
  Uint8List? getBytes(String key) {
    final entry = _entries[key];
    if (entry == null) return null;
    final start = _dataOffset + entry.offset;
    final end = start + entry.length;
    if (start < _dataOffset || end > _raw.length) return null;
    return Uint8List.sublistView(_raw, start, end);
  }
}
