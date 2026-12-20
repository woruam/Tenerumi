import 'dart:convert';
import 'dart:typed_data';

import 'package:xml/xml.dart';
import 'package:xml/xml_events.dart';

/// Shared import contract; configurable only by trusted callers, never by files.
class DocumentLimits {
  final int compressedBytes, xmlBytes, mediaBytes, nodes, pages, layers, points;
  const DocumentLimits({
    this.compressedBytes = 128 * 1024 * 1024,
    this.xmlBytes = 256 * 1024 * 1024,
    this.mediaBytes = 128 * 1024 * 1024,
    this.nodes = 250000,
    this.pages = 10000,
    this.layers = 50000,
    this.points = 1000000,
  });
  static const standard = DocumentLimits();
  static const maxPageDimension = 20000.0;
  static const maxCoordinate = 100000.0;
  static const maxWidth = 1000.0;
}

const _pow10Int = <int>[
  1,
  10,
  100,
  1000,
  10000,
  100000,
  1000000,
  10000000,
  100000000,
  1000000000,
];

const _pow10Double = <double>[
  1.0,
  10.0,
  100.0,
  1000.0,
  10000.0,
  100000.0,
  1000000.0,
  10000000.0,
  100000000.0,
  1000000000.0,
];

bool isAsciiWhitespace(int codeUnit) =>
    codeUnit == 0x20 || (codeUnit >= 0x09 && codeUnit <= 0x0d);

/// Parses a finite decimal number slice without allocating a substring.
///
/// For up to 15 total digits and up to 9 fractional digits, both the scaled
/// integer mantissa (< 10^15 < 2^53) and divisor (<= 10^9 < 2^53) are exact
/// IEEE-754 doubles, so the single division is bit-for-bit identical to
/// [double.tryParse]. All other inputs fall back to [double.tryParse].
double? parseAsciiDouble(String text, int start, int end) {
  if (start >= end) return null;
  var i = start;
  var neg = false;
  var c = text.codeUnitAt(i);
  if (c == 0x2d) {
    neg = true;
    i++;
    if (i >= end) return null;
    c = text.codeUnitAt(i);
  } else if (c == 0x2b) {
    i++;
    if (i >= end) return null;
    c = text.codeUnitAt(i);
  }
  var intPart = 0;
  var digits = 0;
  while (i < end) {
    c = text.codeUnitAt(i);
    final d = c - 0x30;
    if (d < 0 || d > 9) break;
    intPart = intPart * 10 + d;
    digits++;
    if (digits > 15) return double.tryParse(text.substring(start, end));
    i++;
  }
  if (i == end) {
    if (digits == 0) return null;
    final value = intPart.toDouble();
    return neg ? -value : value;
  }
  if (c != 0x2e) return double.tryParse(text.substring(start, end));
  i++;
  var fracPart = 0;
  var fracDigits = 0;
  while (i < end) {
    c = text.codeUnitAt(i);
    final d = c - 0x30;
    if (d < 0 || d > 9) return double.tryParse(text.substring(start, end));
    fracPart = fracPart * 10 + d;
    fracDigits++;
    digits++;
    if (fracDigits > 9 || digits > 15) {
      return double.tryParse(text.substring(start, end));
    }
    i++;
  }
  if (digits == 0) return null;
  final mantissa = fracDigits == 0
      ? intPart.toDouble()
      : (intPart * _pow10Int[fracDigits] + fracPart).toDouble();
  final value = fracDigits == 0
      ? mantissa
      : mantissa / _pow10Double[fracDigits];
  return neg ? -value : value;
}

double documentNumber(
  String? value, {
  double min = -DocumentLimits.maxCoordinate,
  double max = DocumentLimits.maxCoordinate,
}) {
  final number = double.tryParse(value ?? '');
  if (number == null || !number.isFinite || number < min || number > max) {
    throw const FormatException(
      'Dimensione o coordinata del documento non valida',
    );
  }
  return number;
}

class DocumentImportBudget {
  final DocumentLimits limits;
  final Stopwatch _clock = Stopwatch()..start();
  int _media = 0, pointCount = 0, _nodes = 0, _pages = 0, _layers = 0;
  int get mediaBytes => _media;
  int get nodeCount => _nodes;
  int get pageCount => _pages;
  int get layerCount => _layers;
  DocumentImportBudget(this.limits);
  void checkTime() {
    if (_clock.elapsed > const Duration(seconds: 30)) {
      throw const FormatException('Importazione troppo complessa');
    }
  }

  Uint8List media(String text, {Uint8List? invalidFallback}) {
    checkTime();
    final remaining = limits.mediaBytes - _media;
    if (_estimatedMediaBytes(text) > remaining) {
      throw const FormatException('Allegati del documento troppo grandi');
    }
    final Uint8List bytes;
    try {
      bytes = base64Decode(text);
    } on FormatException {
      if (invalidFallback != null) return invalidFallback;
      rethrow;
    }
    _media += bytes.length;
    if (_media > limits.mediaBytes) {
      throw const FormatException('Allegati troppo grandi');
    }
    return bytes;
  }

  void addPredecodedMedia(int byteLength) {
    checkTime();
    if (byteLength < 0 || byteLength > limits.mediaBytes - _media) {
      throw const FormatException('Allegati del documento troppo grandi');
    }
    _media += byteLength;
  }

  void reserveOptionalMedia(String text) {
    // Conservative preflight, without allocating a decoded copy. Optional
    // field decoders keep their own corruption handling after this quota.
    _media += _estimatedMediaBytes(text);
    if (_media > limits.mediaBytes) {
      throw const FormatException('Allegati troppo grandi');
    }
  }

  void reserveOptionalMediaLength(int estimatedBytes) {
    if (estimatedBytes < 0 || estimatedBytes > limits.mediaBytes - _media) {
      throw const FormatException('Allegati troppo grandi');
    }
    _media += estimatedBytes;
  }

  int _estimatedMediaBytes(String text) {
    var estimated = ((text.length + 3) ~/ 4) * 3;
    if (text.endsWith('==')) {
      estimated -= 2;
    } else if (text.endsWith('=')) {
      estimated--;
    }
    return estimated.clamp(0, limits.mediaBytes + 1);
  }

  void points(int count) {
    pointCount += count;
    if (pointCount > limits.points) {
      throw const FormatException('Troppi punti nel documento');
    }
  }

  /// Validated pull-parser event stream enforcing all XML import quotas
  /// without allocating a DOM tree.
  Iterable<XmlEvent> validatedEvents(String text) sync* {
    var depth = 0;
    final stack = <String>[];
    for (final event in parseEvents(
      text,
      validateNesting: true,
      validateDocument: true,
    )) {
      checkTime();
      if (++_nodes > limits.nodes) {
        throw const FormatException('Troppi nodi XML');
      }
      if (event is XmlDoctypeEvent) {
        throw const FormatException('DOCTYPE non consentito');
      }
      if (event is XmlStartElementEvent) {
        if (++depth > 16 || event.attributes.length > 32) {
          throw const FormatException('Struttura XML troppo complessa');
        }
        for (final a in event.attributes) {
          if (a.name.length > 128 || a.value.length > 1024 * 1024) {
            throw const FormatException('Attributo XML troppo grande');
          }
        }
        if (depth == 1) {
          if (event.name != 'xournal' || event.isSelfClosing) {
            throw const FormatException('Documento senza pagine');
          }
        } else if (event.name == 'page' && ++_pages > limits.pages ||
            event.name == 'layer' && ++_layers > limits.layers) {
          throw const FormatException('Troppe pagine o livelli');
        }
        yield event;
        if (event.isSelfClosing) {
          depth--;
        } else {
          stack.add(event.name);
        }
      } else if (event is XmlEndElementEvent) {
        yield event;
        depth--;
        stack.removeLast();
      } else if (depth > 1) {
        final value = event is XmlTextEvent
            ? event.value
            : event is XmlCDATAEvent
            ? event.value
            : '';
        if (value.length > 16 * 1024 * 1024 &&
            ![
              'pdf-attachment',
              'osipp-audio',
              'osipp-flashcard',
              'image',
            ].contains(stack.last)) {
          throw const FormatException('Testo XML troppo grande');
        }
        yield event;
      }
    }
    if (_pages == 0) throw const FormatException('Documento senza pagine');
  }

  /// Pull parser: only one root child (e.g. page) is materialized at a time.
  /// The first yielded element carries root attributes; it has no children.
  Iterable<XmlElement> elements(String text) sync* {
    var depth = 0;
    var events = <XmlEvent>[];
    for (final event in validatedEvents(text)) {
      if (event is XmlStartElementEvent) {
        depth++;
        if (depth == 1) {
          yield XmlElement(XmlName('xournal'), [
            for (final a in event.attributes)
              XmlAttribute(XmlName(a.name), a.value),
          ]);
        } else {
          events.add(event);
        }
        if (event.isSelfClosing) depth--;
      } else if (event is XmlEndElementEvent) {
        if (depth > 1) events.add(event);
        depth--;
      } else if (depth > 1) {
        events.add(event);
      }
      if (depth == 1 && events.isNotEmpty) {
        final nodes = const XmlNodeDecoder().convert(events);
        events = [];
        for (final node in nodes.whereType<XmlElement>()) {
          yield node;
        }
      }
    }
  }
}

void validateDocumentJsonText(String text) {
  var depth = 0;
  var quoted = false, escaped = false;
  for (var i = 0; i < text.length; i++) {
    final c = text.codeUnitAt(i);
    if (quoted) {
      if (escaped) {
        escaped = false;
      } else if (c == 92) {
        escaped = true;
      } else if (c == 34) {
        quoted = false;
      }
    } else if (c == 34) {
      quoted = true;
    } else if (c == 91 || c == 123) {
      if (++depth > 32) throw const FormatException('JSON troppo profondo');
    } else if (c == 93 || c == 125) {
      depth--;
    }
  }
}
