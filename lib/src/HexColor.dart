import 'dart:ui';

/// creates a [Color] from an ARGB or RGB hex [String] known from HTML etc.
/// source: https://stackoverflow.com/a/53905427
class HexColor extends Color {
  static int _hexValue(int codeUnit) {
    if (codeUnit >= 0x30 && codeUnit <= 0x39) return codeUnit - 0x30;
    if (codeUnit >= 0x41 && codeUnit <= 0x46) return codeUnit - 0x37;
    if (codeUnit >= 0x61 && codeUnit <= 0x66) return codeUnit - 0x57;
    return -1;
  }

  static int _getColorFromHex(String hexColor) {
    final len = hexColor.length;
    final start = len > 0 && hexColor.codeUnitAt(0) == 0x23 ? 1 : 0;
    final digits = len - start;
    if (digits == 8) {
      final r1 = _hexValue(hexColor.codeUnitAt(start));
      final r2 = _hexValue(hexColor.codeUnitAt(start + 1));
      final g1 = _hexValue(hexColor.codeUnitAt(start + 2));
      final g2 = _hexValue(hexColor.codeUnitAt(start + 3));
      final b1 = _hexValue(hexColor.codeUnitAt(start + 4));
      final b2 = _hexValue(hexColor.codeUnitAt(start + 5));
      final a1 = _hexValue(hexColor.codeUnitAt(start + 6));
      final a2 = _hexValue(hexColor.codeUnitAt(start + 7));
      if ((r1 | r2 | g1 | g2 | b1 | b2 | a1 | a2) >= 0) {
        return (a1 << 28) |
            (a2 << 24) |
            (r1 << 20) |
            (r2 << 16) |
            (g1 << 12) |
            (g2 << 8) |
            (b1 << 4) |
            b2;
      }
    } else if (digits == 6) {
      final r1 = _hexValue(hexColor.codeUnitAt(start));
      final r2 = _hexValue(hexColor.codeUnitAt(start + 1));
      final g1 = _hexValue(hexColor.codeUnitAt(start + 2));
      final g2 = _hexValue(hexColor.codeUnitAt(start + 3));
      final b1 = _hexValue(hexColor.codeUnitAt(start + 4));
      final b2 = _hexValue(hexColor.codeUnitAt(start + 5));
      if ((r1 | r2 | g1 | g2 | b1 | b2) >= 0) {
        return 0xFF000000 |
            (r1 << 20) |
            (r2 << 16) |
            (g1 << 12) |
            (g2 << 8) |
            (b1 << 4) |
            b2;
      }
    }
    hexColor = hexColor.toUpperCase().replaceAll("#", "");
    if (hexColor.length == 6) {
      hexColor = "FF" + hexColor;
    }
    if (hexColor.length == 8) {
      hexColor = hexColor.substring(6, 8) + hexColor.substring(0, 6);
    }
    return int.parse(hexColor, radix: 16);
  }

  HexColor(String hexColor) : super(_getColorFromHex(hexColor));
}

extension ColorX on Color {
  String toHexTriplet() =>
      '#${(value & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}FF';
}
