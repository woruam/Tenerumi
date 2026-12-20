import 'dart:typed_data';

import 'document_limits.dart';
import 'note_audio.dart';

/// Decoded audio payload extracted before UTF-8/XML parsing while retaining
/// the exact conservative quota metadata that the streaming parser expects.
class ExtractedAudioPayload {
  final Uint8List bytes;
  final int trimmedLength;
  final int estimatedBytes;

  const ExtractedAudioPayload({
    required this.bytes,
    required this.trimmedLength,
    required this.estimatedBytes,
  });
}

/// Result of pre-extracting large pure-base64 element bodies directly from raw
/// decompressed UTF-8 XML bytes.
class ExtractedBase64Xml {
  final Uint8List strippedXmlBytes;
  final Map<int, Uint8List> pdfAttachments;
  final Map<int, ExtractedAudioPayload> audioEntries;
  final Map<int, Uint8List> images;

  const ExtractedBase64Xml({
    required this.strippedXmlBytes,
    required this.pdfAttachments,
    required this.audioEntries,
    required this.images,
  });
}

final Int8List _base64Table = () {
  final table = Int8List(256)..fillRange(0, 256, -1);
  for (var i = 0; i < 26; i++) {
    table[0x41 + i] = i; // A-Z
    table[0x61 + i] = 26 + i; // a-z
  }
  for (var i = 0; i < 10; i++) {
    table[0x30 + i] = 52 + i; // 0-9
  }
  table[0x2b] = 62; // +
  table[0x2f] = 63; // /
  return table;
}();

const int _minScanSize = 128 * 1024;
const int _minExtractBodyBytes = 32 * 1024;

bool _isAsciiWhitespaceByte(int b) =>
    b == 0x20 || b == 0x09 || b == 0x0a || b == 0x0d;

bool _isNameChar(int b) =>
    (b >= 0x41 && b <= 0x5a) ||
    (b >= 0x61 && b <= 0x7a) ||
    (b >= 0x30 && b <= 0x39) ||
    b == 0x2d || // -
    b == 0x5f || // _
    b == 0x2e || // .
    b == 0x3a; // :

bool _matchesAscii(Uint8List bytes, int start, int end, String ascii) {
  if (end - start != ascii.length) return false;
  for (var i = 0; i < ascii.length; i++) {
    if (bytes[start + i] != ascii.codeUnitAt(i)) return false;
  }
  return true;
}

int _estimatedBase64Bytes(Uint8List bytes, int start, int end) {
  final len = end - start;
  var estimated = ((len + 3) ~/ 4) * 3;
  if (len >= 2 && bytes[end - 1] == 0x3d && bytes[end - 2] == 0x3d) {
    estimated -= 2;
  } else if (len >= 1 && bytes[end - 1] == 0x3d) {
    estimated--;
  }
  return estimated;
}

/// Strictly decodes pure RFC 4648 base64 (with optional leading/trailing ASCII
/// whitespace, matching `.trim()` + `base64Decode`). Rejects any interior
/// whitespace, `<`, `&`, `]`, non-ASCII bytes, invalid length, or invalid
/// padding by returning `null` so callers can fall back to the XML parser.
Uint8List? decodeStrictBase64Slice(Uint8List src, int start, int end) {
  var s = start;
  var e = end;
  while (s < e && _isAsciiWhitespaceByte(src[s])) {
    s++;
  }
  while (e > s && _isAsciiWhitespaceByte(src[e - 1])) {
    e--;
  }
  final len = e - s;
  if (len == 0) return Uint8List(0);
  if ((len & 3) != 0) return null;

  var pad = 0;
  if (src[e - 1] == 0x3d) pad++;
  if (pad == 1 && src[e - 2] == 0x3d) pad++;
  final outLen = (len >> 2) * 3 - pad;
  final out = Uint8List(outLen);
  final table = _base64Table;

  var i = s;
  var o = 0;
  final lastQuad = e - 4;
  while (i < lastQuad) {
    final a = table[src[i]];
    final b = table[src[i + 1]];
    final c = table[src[i + 2]];
    final d = table[src[i + 3]];
    if ((a | b | c | d) < 0) return null;
    final v = (a << 18) | (b << 12) | (c << 6) | d;
    out[o] = (v >> 16) & 0xff;
    out[o + 1] = (v >> 8) & 0xff;
    out[o + 2] = v & 0xff;
    i += 4;
    o += 3;
  }

  final a = table[src[i]];
  final b = table[src[i + 1]];
  if ((a | b) < 0) return null;
  if (pad == 0) {
    final c = table[src[i + 2]];
    final d = table[src[i + 3]];
    if ((c | d) < 0) return null;
    final v = (a << 18) | (b << 12) | (c << 6) | d;
    out[o] = (v >> 16) & 0xff;
    out[o + 1] = (v >> 8) & 0xff;
    out[o + 2] = v & 0xff;
  } else if (pad == 1) {
    final c = table[src[i + 2]];
    // Reject non-zero trailing pad bits, matching Dart's strict base64Decode.
    if (c < 0 || (c & 0x03) != 0) return null;
    final v = (a << 18) | (b << 12) | (c << 6);
    out[o] = (v >> 16) & 0xff;
    out[o + 1] = (v >> 8) & 0xff;
  } else {
    if ((b & 0x0f) != 0) return null;
    final v = (a << 18) | (b << 12);
    out[o] = (v >> 16) & 0xff;
  }
  return out;
}

/// Attempts to pre-extract large pure-base64 bodies of `<pdf-attachment>`,
/// `<osipp-audio>`, and `<image>` directly from raw UTF-8 XML bytes without
/// copying those payloads into Dart `String`s or scanning them in `package:xml`.
///
/// Returns `null` if nothing qualifies or if ANY non-trivial XML construct
/// (DOCTYPE, comments, CDATA, processing instructions other than `<?xml ...?>`,
/// entities, mismatched tags, invalid base64, quota edge cases) is encountered,
/// guaranteeing the exact original `utf8.decode` + `validatedEvents` path runs.
ExtractedBase64Xml? tryExtractLargeBase64FromXml(
  Uint8List bytes,
  DocumentLimits limits,
  DocumentImportBudget budget,
) {
  final len = bytes.length;
  if (len < _minScanSize) return null;

  final pdfAttachments = <int, Uint8List>{};
  final audioEntries = <int, ExtractedAudioPayload>{};
  final images = <int, Uint8List>{};
  final stack = <String>[];

  BytesBuilder? stripped;
  var copyFrom = 0;
  var estimatedMedia = 0;
  var pdfOrdinal = 0;
  var audioOrdinal = 0;
  var imageOrdinal = 0;
  var i = 0;

  while (i < len) {
    // Fast scan to next '<'.
    final lt = _indexOfByte(bytes, 0x3c, i);
    if (lt < 0) break;
    if (lt + 1 >= len) return null;

    final next = bytes[lt + 1];
    if (next == 0x3f) {
      // Allow a single standard leading XML declaration only.
      if (stack.isNotEmpty ||
          lt + 5 >= len ||
          bytes[lt + 2] != 0x78 || // x
          bytes[lt + 3] != 0x6d || // m
          bytes[lt + 4] != 0x6c || // l
          !_isAsciiWhitespaceByte(bytes[lt + 5])) {
        return null;
      }
      var close = lt + 6;
      while (close + 1 < len &&
          !(bytes[close] == 0x3f && bytes[close + 1] == 0x3e)) {
        close++;
      }
      if (close + 1 >= len) return null;
      i = close + 2;
      continue;
    }
    if (next == 0x21) {
      // DOCTYPE, comments, or CDATA: fall back to full XML validator.
      return null;
    }

    if (next == 0x2f) {
      // Closing tag </name>
      final nameStart = lt + 2;
      var p = nameStart;
      while (p < len && _isNameChar(bytes[p])) {
        if (bytes[p] == 0x3a)
          return null; // Namespace prefix: fall back cleanly.
        p++;
      }
      if (p == nameStart || stack.isEmpty) return null;
      final expected = stack.last;
      if (!_matchesAscii(bytes, nameStart, p, expected)) return null;
      while (p < len && _isAsciiWhitespaceByte(bytes[p])) {
        p++;
      }
      if (p >= len || bytes[p] != 0x3e) return null;
      stack.removeLast();
      i = p + 1;
      continue;
    }

    // Opening tag <name ...>
    final nameStart = lt + 1;
    var p = nameStart;
    while (p < len && _isNameChar(bytes[p])) {
      if (bytes[p] == 0x3a) return null; // Namespace prefix: fall back cleanly.
      p++;
    }
    if (p == nameStart) return null;
    final nameEnd = p;
    final tagDepth = stack.length + 1;
    if (tagDepth > 16) return null;

    var quote = 0;
    while (p < len) {
      final b = bytes[p];
      if (quote != 0) {
        if (b == quote) quote = 0;
      } else if (b == 0x22 || b == 0x27) {
        quote = b;
      } else if (b == 0x3e) {
        break;
      } else if (b == 0x3c) {
        return null;
      }
      p++;
    }
    if (p >= len || quote != 0) return null;

    var beforeGt = p - 1;
    while (beforeGt > nameStart && _isAsciiWhitespaceByte(bytes[beforeGt])) {
      beforeGt--;
    }
    final isSelfClosing = bytes[beforeGt] == 0x2f;
    final tagEnd = p + 1;

    final nameLen = nameEnd - nameStart;
    var candidateKind = 0; // 1 = pdf, 2 = audio, 3 = image
    if (!isSelfClosing) {
      if (tagDepth == 2 &&
          nameLen == 14 &&
          _matchesAscii(bytes, nameStart, nameEnd, 'pdf-attachment')) {
        if (stack[0] == 'xournal') candidateKind = 1;
      } else if (tagDepth == 2 &&
          nameLen == 11 &&
          _matchesAscii(bytes, nameStart, nameEnd, 'osipp-audio')) {
        if (stack[0] == 'xournal') candidateKind = 2;
      } else if (tagDepth == 4 &&
          nameLen == 5 &&
          _matchesAscii(bytes, nameStart, nameEnd, 'image')) {
        if (stack[0] == 'xournal' &&
            stack[1] == 'page' &&
            stack[2] == 'layer') {
          candidateKind = 3;
        }
      }
    }

    if (candidateKind == 0) {
      if (!isSelfClosing) {
        // Only allocate tag name string for structural tags we track.
        final tagName = String.fromCharCodes(bytes, nameStart, nameEnd);
        stack.add(tagName);
      }
      i = tagEnd;
      continue;
    }

    final tagName = candidateKind == 1
        ? 'pdf-attachment'
        : (candidateKind == 2 ? 'osipp-audio' : 'image');
    final ordinal = candidateKind == 1
        ? pdfOrdinal++
        : (candidateKind == 2 ? audioOrdinal++ : imageOrdinal++);

    // Locate the matching closing tag right after the text body.
    final closeLt = _indexOfByte(bytes, 0x3c, tagEnd);
    if (closeLt < 0) return null;
    final bodyLen = closeLt - tagEnd;

    if (bodyLen >= _minExtractBodyBytes &&
        closeLt + 2 + tagName.length < len &&
        bytes[closeLt + 1] == 0x2f &&
        _matchesAscii(
          bytes,
          closeLt + 2,
          closeLt + 2 + tagName.length,
          tagName,
        )) {
      var closeP = closeLt + 2 + tagName.length;
      while (closeP < len && _isAsciiWhitespaceByte(bytes[closeP])) {
        closeP++;
      }
      if (closeP < len && bytes[closeP] == 0x3e) {
        budget.checkTime();
        var trimStart = tagEnd;
        var trimEnd = closeLt;
        while (trimStart < trimEnd &&
            _isAsciiWhitespaceByte(bytes[trimStart])) {
          trimStart++;
        }
        while (trimEnd > trimStart &&
            _isAsciiWhitespaceByte(bytes[trimEnd - 1])) {
          trimEnd--;
        }
        final trimmedLen = trimEnd - trimStart;
        final est = _estimatedBase64Bytes(bytes, trimStart, trimEnd);
        if (estimatedMedia + est <= limits.mediaBytes) {
          final canDecodeAudio =
              candidateKind != 2 ||
              (trimmedLen <= maxRecordingBytes * 4 ~/ 3 + 4);
          if (canDecodeAudio) {
            final decoded = decodeStrictBase64Slice(bytes, trimStart, trimEnd);
            if (decoded != null) {
              if (candidateKind == 1) {
                pdfAttachments[ordinal] = decoded;
                estimatedMedia += decoded.length;
              } else if (candidateKind == 3) {
                images[ordinal] = decoded;
                estimatedMedia += decoded.length;
              } else if (decoded.length <= maxRecordingBytes) {
                audioEntries[ordinal] = ExtractedAudioPayload(
                  bytes: decoded,
                  trimmedLength: trimmedLen,
                  estimatedBytes: est,
                );
                estimatedMedia += est;
              } else {
                // Exceeds single-recording limit: let original optional decoder
                // preserve its exact warning path.
                stack.add(tagName);
                i = tagEnd;
                continue;
              }
              stripped ??= BytesBuilder(copy: false);
              stripped.add(Uint8List.sublistView(bytes, copyFrom, tagEnd));
              copyFrom = closeLt;
              i = closeP + 1;
              continue;
            } else if (candidateKind != 2) {
              // Non-base64 inside pdf-attachment/image (entity, CDATA, corrupt):
              // bail out to the exact original path.
              return null;
            }
          }
        } else if (candidateKind != 2) {
          // Near media quota: let original path throw the exact quota error.
          return null;
        }
      }
    }

    stack.add(tagName);
    i = tagEnd;
  }

  if (stripped == null) return null;
  stripped.add(Uint8List.sublistView(bytes, copyFrom, len));
  return ExtractedBase64Xml(
    strippedXmlBytes: stripped.takeBytes(),
    pdfAttachments: pdfAttachments,
    audioEntries: audioEntries,
    images: images,
  );
}

int _indexOfByte(Uint8List bytes, int target, int start) {
  final len = bytes.length;
  if (target == 0x3c) {
    // 32-bit SWAR scan for '<' (safe across Dart native, JS, and WASM).
    // Symmetric byte pattern makes the check endian-independent.
    var i = start;
    final misalign = (bytes.offsetInBytes + i) & 3;
    if (misalign != 0) {
      final headEnd = (i + (4 - misalign)).clamp(0, len);
      while (i < headEnd) {
        if (bytes[i] == 0x3c) return i;
        i++;
      }
    }
    final wordCount = (len - i) >> 2;
    if (wordCount > 0) {
      final words = Uint32List.view(
        bytes.buffer,
        bytes.offsetInBytes + i,
        wordCount,
      );
      const pattern = 0x3c3c3c3c;
      const ones = 0x01010101;
      const highs = 0x80808080;
      for (var w = 0; w < wordCount; w++) {
        final x = words[w] ^ pattern;
        if (((x - ones) & ~x & highs) != 0) {
          final base = i + (w << 2);
          if (bytes[base] == 0x3c) return base;
          if (bytes[base + 1] == 0x3c) return base + 1;
          if (bytes[base + 2] == 0x3c) return base + 2;
          return base + 3;
        }
      }
      i += wordCount << 2;
    }
    while (i < len) {
      if (bytes[i] == 0x3c) return i;
      i++;
    }
    return -1;
  }
  for (var i = start; i < len; i++) {
    if (bytes[i] == target) return i;
  }
  return -1;
}
