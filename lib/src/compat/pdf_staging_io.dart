import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pdf/pdf.dart';

import 'backup_staging_io.dart';

const diskPdfStaging = true;
const _magic = [0x4f, 0x53, 0x50, 0x31]; // "OSP1"
const _maxPageBytes = 32 * 1024 * 1024;
const _maxStagingBytes = 1024 * 1024 * 1024;
const _writeBatchBytes = 256 * 1024;
final _emptyFloat64 = Float64List(0);

class PdfStagingSession {
  PdfStagingSession(this.root, this.usedBytes);
  final String root;
  int usedBytes;

  void reserve(int bytes) {
    if (usedBytes + bytes > _maxStagingBytes) {
      throw StateError('Limite dello staging raggiunto');
    }
    usedBytes += bytes;
  }
}

Future<String> createPdfStaging() => createStaging();

Future<PdfStagingSession> createPdfStagingSession() async {
  final info = await createStagingWithUsage();
  return PdfStagingSession(info.path, info.usedBytes);
}

Future<Map<String, Object>> stagePdfPage(
  String root,
  int index,
  Map<String, Object> page, {
  PdfStagingSession? session,
}) async {
  Future<void> reserve(int additional) async {
    if (session != null) {
      session.reserve(additional);
    } else {
      await checkQuota(root, additional);
    }
  }

  final parts = <Map<String, Object>>[];
  final binaryParts = <Float64List>[];
  var binaryBytes = 0;

  for (final source in page['parts'] as List<Map<String, Object>>) {
    final part = Map<String, Object>.of(source);
    if (part['png'] is Uint8List) {
      final bytes = part.remove('png') as Uint8List;
      final hash =
          part['imageKey'] as String? ?? sha256.convert(bytes).toString();
      final file = File('$root/$hash.png');
      if (!await file.exists()) {
        await reserve(bytes.length);
        await file.writeAsBytes(bytes, flush: false);
      }
      part['pngPath'] = file.path;
      part['imageKey'] = hash;
    }
    final ink = part['ink'];
    if (ink is Float64List) {
      part.remove('ink');
      if (ink.isNotEmpty) {
        part['inkOffset'] = binaryBytes;
        part['inkLength'] = ink.length;
        binaryParts.add(ink);
        binaryBytes += ink.lengthInBytes;
      } else {
        part['inkLength'] = 0;
      }
    }
    final cuts = part['cuts'];
    if (cuts is Float64List) {
      part.remove('cuts');
      if (cuts.isNotEmpty) {
        part['cutsOffset'] = binaryBytes;
        part['cutsLength'] = cuts.length;
        binaryParts.add(cuts);
        binaryBytes += cuts.lengthInBytes;
      } else {
        part['cutsLength'] = 0;
      }
    }
    parts.add(part);
  }

  final headerBytes = utf8.encode(jsonEncode({...page, 'parts': parts}));
  final rawPrefix = 8 + headerBytes.length;
  final alignedPrefix = (rawPrefix + 7) & ~7;
  final totalBytes = alignedPrefix + binaryBytes;
  if (totalBytes > _maxPageBytes) {
    throw StateError('Pagina PDF oltre il budget di lavoro');
  }
  await reserve(totalBytes);

  final file = File('$root/page-$index.bin');
  final sink = await file.open(mode: FileMode.write);
  try {
    final prefix = Uint8List(alignedPrefix);
    prefix.setRange(0, 4, _magic);
    ByteData.sublistView(prefix)
        .setUint32(4, headerBytes.length, Endian.little);
    prefix.setRange(8, 8 + headerBytes.length, headerBytes);

    // Coalesce header and stroke/cut payloads into bounded asynchronous writes
    // so staging neither blocks the UI thread with sync I/O nor spawns a Future
    // per stroke or cut.
    final batchSize = totalBytes < _writeBatchBytes
        ? totalBytes
        : _writeBatchBytes;
    final batch = Uint8List(batchSize);
    var used = 0;

    Future<void> flushBatch() async {
      if (used == 0) return;
      await sink.writeFrom(batch, 0, used);
      used = 0;
    }

    Future<void> writeChunk(Uint8List chunk) async {
      if (chunk.isEmpty) return;
      if (chunk.length >= batch.length) {
        await flushBatch();
        await sink.writeFrom(chunk);
        return;
      }
      if (used + chunk.length > batch.length) {
        await flushBatch();
      }
      batch.setRange(used, used + chunk.length, chunk);
      used += chunk.length;
    }

    await writeChunk(prefix);
    for (final chunk in binaryParts) {
      await writeChunk(
        Uint8List.view(chunk.buffer, chunk.offsetInBytes, chunk.lengthInBytes),
      );
    }
    await flushBatch();
  } finally {
    await sink.close();
  }
  return {
    'path': file.path,
    'width': page['width']!,
    'height': page['height']!,
  };
}

Map<String, Object> readPdfPage(Map<String, Object> entry) {
  final file = File(entry['path'] as String);
  final length = file.lengthSync();
  if (length > _maxPageBytes || length < 8) {
    throw StateError('Pagina PDF troppo grande');
  }
  final raw = file.readAsBytesSync();
  if (raw[0] != _magic[0] ||
      raw[1] != _magic[1] ||
      raw[2] != _magic[2] ||
      raw[3] != _magic[3]) {
    throw const FormatException('Intestazione pagina PDF non valida');
  }
  final headerLen = ByteData.sublistView(raw).getUint32(4, Endian.little);
  final rawPrefix = 8 + headerLen;
  final alignedPrefix = (rawPrefix + 7) & ~7;
  if (alignedPrefix > raw.length) {
    throw const FormatException('Pagina PDF troncata');
  }
  final page = Map<String, Object>.from(
    jsonDecode(utf8.decode(Uint8List.sublistView(raw, 8, rawPrefix))) as Map,
  );
  final payloadBytes = raw.length - alignedPrefix;

  Float64List readDoubles(int offset, int count) {
    if (count == 0) return _emptyFloat64;
    if (offset < 0 ||
        count < 0 ||
        offset % 8 != 0 ||
        offset + count * 8 > payloadBytes) {
      throw const FormatException('Dati pagina PDF non validi');
    }
    final byteStart = alignedPrefix + offset;
    final byteLength = count * 8;
    if ((raw.offsetInBytes + byteStart) % 8 == 0 &&
        Endian.host == Endian.little) {
      return Float64List.view(raw.buffer, raw.offsetInBytes + byteStart, count);
    }
    final aligned = Uint8List(byteLength);
    aligned.setRange(0, byteLength, raw, byteStart);
    return Float64List.view(aligned.buffer);
  }

  page['parts'] = (page['parts'] as List).map((v) {
    final part = Map<String, Object>.from(v as Map);
    final inkOffset = part.remove('inkOffset');
    final inkLength = part.remove('inkLength');
    if (inkLength == 0) {
      part['ink'] = _emptyFloat64;
    } else if (inkOffset is int && inkLength is int) {
      part['ink'] = readDoubles(inkOffset, inkLength);
    } else if (part['ink'] is List) {
      part['ink'] = (part['ink'] as List)
          .map(
            (line) => (line as List).map((n) => (n as num).toDouble()).toList(),
          )
          .toList();
    }
    final cutsOffset = part.remove('cutsOffset');
    final cutsLength = part.remove('cutsLength');
    if (cutsLength == 0) {
      part['cuts'] = _emptyFloat64;
    } else if (cutsOffset is int && cutsLength is int) {
      part['cuts'] = readDoubles(cutsOffset, cutsLength);
    } else if (part['cuts'] is List) {
      part['cuts'] = (part['cuts'] as List)
          .map(
            (line) => (line as List).map((n) => (n as num).toDouble()).toList(),
          )
          .toList();
    }
    if (part['textLines'] is List) {
      part['textLines'] = (part['textLines'] as List)
          .map((v) => Map<String, Object>.from(v as Map))
          .toList();
    }
    return part;
  }).toList();
  return page;
}

Uint8List readPdfImage(String path) {
  final file = File(path);
  if (file.lengthSync() > _maxPageBytes) {
    throw StateError('Immagine PDF troppo grande');
  }
  return file.readAsBytesSync();
}

Future<Uint8List> readPdfResult(String path) async {
  if (await File(path).length() > 128 * 1024 * 1024) {
    throw StateError('PDF troppo grande');
  }
  return File(path).readAsBytes();
}

Future<void> disposePdfStaging(String root) => disposeStaging(root);

class DiskPdfStream extends PdfStream {
  DiskPdfStream(String path)
    : _file = File(path).openSync(mode: FileMode.write);
  final RandomAccessFile _file;
  final _buffer = Uint8List(65536);
  int _used = 0, _position = 0;
  @override
  int get offset => _position;
  void _flush() {
    if (_used > 0) {
      _file.writeFromSync(_buffer, 0, _used);
      _used = 0;
    }
  }

  @override
  void putByte(int byte) {
    if (_position >= 128 * 1024 * 1024) throw StateError('PDF oltre 128 MiB');
    _buffer[_used++] = byte;
    _position++;
    if (_used == _buffer.length) _flush();
  }

  @override
  void putBytes(List<int> bytes) {
    if (_position + bytes.length > 128 * 1024 * 1024) {
      throw StateError('PDF oltre 128 MiB');
    }
    if (bytes.length >= _buffer.length) {
      _flush();
      _file.writeFromSync(bytes);
      _position += bytes.length;
      return;
    }
    var at = 0;
    while (at < bytes.length) {
      final count = (bytes.length - at).clamp(0, _buffer.length - _used);
      _buffer.setRange(_used, _used + count, bytes, at);
      _used += count;
      at += count;
      _position += count;
      if (_used == _buffer.length) _flush();
    }
  }

  @override
  void setBytes(int offset, Iterable<int> bytes) {
    _flush();
    final current = _file.positionSync();
    _file.setPositionSync(offset);
    _file.writeFromSync(bytes.toList());
    _file.setPositionSync(current);
  }

  @override
  void putStream(PdfStream stream) => putBytes(stream.output());
  @override
  Uint8List output() => throw UnsupportedError('Usare il file PDF prodotto');
  void close() {
    _flush();
    _file.flushSync();
    _file.closeSync();
  }
}
