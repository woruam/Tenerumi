import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../document_limits.dart';

const _xmlBatchChars = 64 * 1024;

Uint8List compressXml(Iterable<String> parts) =>
    compressBytes(_batchXmlUtf8(parts));

Iterable<List<int>> _batchXmlUtf8(Iterable<String> parts) sync* {
  final buffer = StringBuffer();
  for (final part in parts) {
    if (part.isEmpty) continue;
    if (part.length >= _xmlBatchChars) {
      if (buffer.isNotEmpty) {
        yield utf8.encode(buffer.toString());
        buffer.clear();
      }
      yield utf8.encode(part);
      continue;
    }
    if (buffer.isNotEmpty && buffer.length + part.length > _xmlBatchChars) {
      yield utf8.encode(buffer.toString());
      buffer.clear();
    }
    buffer.write(part);
  }
  if (buffer.isNotEmpty) {
    yield utf8.encode(buffer.toString());
  }
}

Uint8List compressBytes(Iterable<List<int>> parts) {
  final output = BytesBuilder(copy: false);
  final encoder = GZipCodec(level: 1).encoder
      .startChunkedConversion(_Output(output));
  var length = 0;
  try {
    for (final part in parts) {
      final bytes = part;
      length += bytes.length;
      if (length > DocumentLimits.standard.xmlBytes) {
        throw const FormatException(
          'Appunto oltre il limite XML di riapertura',
        );
      }
      encoder.add(bytes);
    }
  } finally {
    encoder.close();
  }
  return output.takeBytes();
}

class _Output implements Sink<List<int>> {
  final BytesBuilder output;
  _Output(this.output);
  @override
  void add(List<int> bytes) => output.add(bytes);
  @override
  void close() {}
}
