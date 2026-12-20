import 'package:xournalpp/src/app_brand.dart';
import 'package:xournalpp/widgets/app_snack_bar.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:crypto/crypto.dart';

import 'note_audio.dart';
import 'note_flashcards.dart';
import 'paper_template.dart';
import 'document_limits.dart';
import 'bounded_archive.dart';
import 'xpp_base64_extract.dart';
import 'compat/xml_compression_web.dart'
    if (dart.library.io) 'compat/xml_compression_io.dart'
    as compression;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/foundation.dart';

import 'package:xournalpp/src/compat/file_picker_cross.dart';
import 'package:flutter/material.dart';
import 'package:transparent_image/transparent_image.dart';
import 'package:xml/xml.dart';
import 'package:xml/xml_events.dart';
import 'package:xournalpp/l10n/app_localizations.dart';
import 'package:xournalpp/layer_contents/XppImage.dart';
import 'package:xournalpp/layer_contents/XppStroke.dart';
import 'package:xournalpp/layer_contents/XppTexImage.dart';
import 'package:xournalpp/layer_contents/XppText.dart';
import 'package:xournalpp/pages/WorkspacePage.dart';
import 'package:xournalpp/src/HexColor.dart';
import 'package:xournalpp/src/PdfImage.dart';
import 'package:xournalpp/src/XppBackground.dart';
import 'package:xournalpp/src/XppPageSize.dart';
import 'package:xournalpp/src/content_snapshot.dart';

import 'XppLayer.dart';
import 'XppPage.dart';

// Callback fittizio necessario per attraversare l'Isolate in sicurezza
Future<FilePickerCross> _dummyOnUnavailable(String? p) async =>
    throw Exception('Dummy');

/// Thrown when a caller cancels a [ProgressiveDocumentOpen] before completion.
class ProgressiveOpenCancelledException implements Exception {
  const ProgressiveOpenCancelledException();

  @override
  String toString() => 'ProgressiveOpenCancelledException';
}

/// Strictly read-only preview of the first real page emitted during a
/// single-pass streaming import. Never edit, save, export, or persist this
/// object in recents, session state, or autosave.
class XppPagePreview {
  final XppPage page;
  final String title;
  final Map<String, Uint8List> attachments;

  const XppPagePreview({
    required this.page,
    required this.title,
    this.attachments = const {},
  });
}

/// Handle for a single-pass progressive `.xopp` import.
class ProgressiveDocumentOpen {
  ProgressiveDocumentOpen._({
    required this.preview,
    required this.complete,
    required VoidCallback onCancel,
  }) : _onCancel = onCancel;

  final Future<XppPagePreview?> preview;
  final Future<XppFile> complete;
  final void Function() _onCancel;
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _onCancel();
  }
}

class _ProgressiveMessage {
  final String kind; // 'preview' | 'done' | 'error'
  final XppPage? previewPage;
  final Map<String, Uint8List>? previewAttachments;
  final XppFile? file;
  final List<String>? omittedAttachments;
  final Object? error;
  final StackTrace? stackTrace;

  const _ProgressiveMessage._({
    required this.kind,
    this.previewPage,
    this.previewAttachments,
    this.file,
    this.omittedAttachments,
    this.error,
    this.stackTrace,
  });

  factory _ProgressiveMessage.preview(
    XppPage page,
    Map<String, Uint8List> attachments,
  ) => _ProgressiveMessage._(
    kind: 'preview',
    previewPage: page,
    previewAttachments: attachments,
  );

  factory _ProgressiveMessage.done(
    XppFile file,
    List<String> omittedAttachments,
  ) => _ProgressiveMessage._(
    kind: 'done',
    file: file,
    omittedAttachments: omittedAttachments,
  );

  factory _ProgressiveMessage.error(Object error, StackTrace stackTrace) =>
      _ProgressiveMessage._(
        kind: 'error',
        error: error,
        stackTrace: stackTrace,
      );
}

class XppFile {
  static final _documentIdPattern = RegExp(r'^[a-zA-Z0-9_-]{1,100}$');
  static final _drivePathPattern = RegExp(r'^[a-zA-Z]:/');
  static final _safeFileNamePattern = RegExp(r'[<>:"/\\|?*\x00-\x1f]');

  XppFile({
    this.title,
    this.pages,
    this.previewImage,
    this.sourcePath,
    this.modifiedAt,
    this.tag,
    this.autoGeneratePages = false,
    PaperSettings? defaultPaper,
    String? documentId,
    String? localId,
    this.originHash,
    List<String>? importWarnings,
    Map<String, Uint8List>? pdfAttachments,
    Map<String, NoteRecording>? recordings,
    Map<String, NoteFlashcard>? flashcards,
  }) : documentId =
           (documentId != null && _documentIdPattern.hasMatch(documentId)
               ? documentId
               : null) ??
           '${DateTime.now().microsecondsSinceEpoch}-${math.Random.secure().nextInt(1 << 32)}',
       localId =
           localId ??
           '${DateTime.now().microsecondsSinceEpoch}-${math.Random.secure().nextInt(1 << 32)}',
       importWarnings = importWarnings ?? [],
       pdfAttachments = pdfAttachments ?? {},
       recordings = recordings ?? {},
       flashcards = flashcards ?? {},
       defaultPaper =
           defaultPaper ??
           PaperSettings.fromBackground(
             pages?.firstOrNull?.background,
             pages?.firstOrNull?.pageSize,
           );
  final String documentId;
  String localId;
  String? originHash;
  final List<String> importWarnings;
  bool get requiresSaveCopy => importWarnings.isNotEmpty;

  /// This identity is never read from XML and never grants access to a path.
  String get recoveryKey => recoveryKeyFor(sourcePath, localId);
  static String recoveryKeyFor(String? path, String localId) {
    if (path == null || path.isEmpty) return 'local-$localId';
    var normalized = path.replaceAll('\\', '/');
    if (_drivePathPattern.hasMatch(normalized) || normalized.startsWith('//'))
      normalized = normalized.toLowerCase();
    return 'origin-${sha256.convert(utf8.encode(normalized))}-local-$localId';
  }

  bool recovered = false;
  DateTime? modifiedAt;
  String? tag;
  bool autoGeneratePages;
  final PaperSettings defaultPaper;
  int importedXmlBytes = 0,
      importedMediaBytes = 0,
      importedNodes = 0,
      importedPoints = 0,
      importedPages = 0,
      importedLayers = 0;

  static XppFile empty({
    String? title,
    String? tag,
    XppPageSize? pageSize,
    Color? background,
    XppBackground Function(XppPageSize size)? template,
  }) {
    XppPageSize defaultSize =
        pageSize ?? XppPageSize(width: 595.28, height: 841.89);
    XppPage newPage = XppPage.empty(
      background: background,
      template: template?.call(defaultSize),
    );
    newPage.pageSize = defaultSize;
    if (newPage.background != null) {
      newPage.background!.size = defaultSize;
    }
    return XppFile(
      title: title,
      tag: tag,
      autoGeneratePages: true,
      pages: [newPage],
      modifiedAt: DateTime.now().toUtc(),
    );
  }

  static Future<XppFile> importPdf({
    required FilePickerCross pdf,
    DocumentLimits limits = DocumentLimits.standard,
  }) async {
    final bytes = pdf.toUint8List();
    if (bytes.length > limits.compressedBytes ||
        bytes.length > limits.mediaBytes) {
      throw const FormatException('PDF troppo grande');
    }
    final sizes = await pdfPageSizes(pdf, limits: limits);
    final pdfName = pdf.path ?? 'background.pdf';
    XppFile file =
        XppFile.empty(
            title: titleFromPath(pdf.fileName),
            pageSize: sizes.first,
            template: (size) => XppBackgroundSolidPlain(size: size),
          )
          ..autoGeneratePages = false
          ..pages!.clear();
    file.pdfAttachments[pdfName] = bytes;
    Future<FilePickerCross> onUnavailable(String? p) async => pdf;

    for (int i = 0; i < sizes.length; i++) {
      final size = sizes[i];
      file.pages!.add(
        XppPage.empty()
          ..pageSize = size
          ..background = XppBackgroundPdf(
            onUnavailable: onUnavailable,
            page: i,
            filename: pdfName,
          ),
      );
    }
    return file;
  }

  static void openAndEdit({required BuildContext context}) async {
    final l10n = AppLocalizations.of(context);
    final snackBarController = showAppProgressSnackBar(
      context,
      content: Text(l10n.loadingFile),
    );
    XppFile file;
    try {
      file = await open(
        (percentage) => null,
        (_) async => throw Exception('File mancante'),
      );

      snackBarController.close();
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (context) => WorkspacePage(initialFile: file),
        ),
      );
    } catch (e) {
      snackBarController.close();
      showDialog(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(l10n.noFileSelected),
          content: Text(l10n.youDidNotSelectAnyFile),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(l10n.close),
            ),
          ],
        ),
      );
    }
  }

  static Future<XppFile> open(
    Function(double) percentageCallback,
    FileNotAvailableCallback onUnavailable,
  ) async {
    FilePickerCross rawFile = await FilePickerCross.importFromStorage(
      type: FileTypeCross.custom,
      fileExtension: 'xopp,pdf',
      preferHash: true,
    );
    XppFile file = await fromFilePickerCross(
      rawFile,
      percentageCallback,
      onUnavailable,
    );
    return file;
  }

  /// -------------------------------------------------------------------------
  /// IL CUORE DELL'OTTIMIZZAZIONE: DECODIFICA E PARSING IN UN ISOLATE
  /// -------------------------------------------------------------------------
  static Future<XppFile> fromFilePickerCross(
    FilePickerCross rawFile,
    Function(double)? percentageCallback,
    FileNotAvailableCallback onUnavailable, {
    DocumentLimits limits = DocumentLimits.standard,
  }) async {
    if (percentageCallback != null) percentageCallback(0.0);

    // 1. Estraiamo il titolo e i byte puri SUL MAIN THREAD prima di inviarli
    final title = titleFromPath(rawFile.path);
    Uint8List fileBytes = rawFile.toUint8List();
    if (fileBytes.length > limits.compressedBytes) {
      throw const FormatException('Appunto troppo grande');
    }

    // PDF exports from older versions are actual PDFs, not gzip archives.
    // Route by content so a renamed Xournal document still uses bounded gzip.
    if (_hasPdfHeader(fileBytes)) {
      final file = await importPdf(pdf: rawFile, limits: limits);
      percentageCallback?.call(1.0);
      return file;
    }

    // 2. LANCIO DELL'ISOLATE: Tutto il codice qui dentro non blocca l'interfaccia
    // e pulirà la memoria RAM immediatamente appena finito!
    final precomputedHash = rawFile.precomputedHash;
    final useParallelHash =
        precomputedHash == null && !kIsWeb && fileBytes.length >= 1024 * 1024;
    final hashFuture = useParallelHash
        ? compute(_hashBytes, TransferableTypedData.fromList([fileBytes]))
        : null;
    Object? hashError;
    StackTrace? hashStack;
    final safeHashFuture = hashFuture?.catchError((Object e, StackTrace st) {
      hashError = e;
      hashStack = st;
      return '';
    });

    XppFile parsedFile = await compute(_parseFile, <String, Object?>{
      'title': title,
      'path': rawFile.path,
      'bytes': kIsWeb ? fileBytes : TransferableTypedData.fromList([fileBytes]),
      'limits': limits,
      'skipHash': precomputedHash != null || useParallelHash,
    });
    if (precomputedHash != null) {
      parsedFile.originHash = precomputedHash;
    } else if (safeHashFuture != null) {
      final hash = await safeHashFuture;
      if (hashError != null) {
        Error.throwWithStackTrace(hashError!, hashStack!);
      }
      parsedFile.originHash = hash;
    }

    _bindAttachments(parsedFile);
    percentageCallback?.call(1.0);
    return parsedFile;
  }

  /// Opens a `.xopp` document in a single parsing pass, emitting a strictly
  /// read-only preview of the first real page as soon as it is parsed (when
  /// beneficial and safe) while the exact same isolate continues validating and
  /// parsing the remaining pages.
  ///
  /// The preview MUST NEVER be edited, saved, exported, or persisted into
  /// recents, workspace session, or autosave.
  static ProgressiveDocumentOpen openProgressive(
    FilePickerCross rawFile, {
    DocumentLimits limits = DocumentLimits.standard,
    bool emitPreview = true,
  }) {
    final title = titleFromPath(rawFile.path);
    final Uint8List fileBytes = rawFile.toUint8List();
    if (fileBytes.length > limits.compressedBytes) {
      final error = const FormatException('Appunto troppo grande');
      return ProgressiveDocumentOpen._(
        preview: Future.value(null),
        complete: Future.error(error),
        onCancel: () {},
      );
    }

    if (kIsWeb || _hasPdfHeader(fileBytes)) {
      var cancelled = false;
      final future =
          fromFilePickerCross(
            rawFile,
            null,
            (_) async => throw StateError('Seleziona l’allegato di sfondo'),
            limits: limits,
          ).then((file) {
            if (cancelled) throw const ProgressiveOpenCancelledException();
            return file;
          });
      return ProgressiveDocumentOpen._(
        preview: Future.value(null),
        complete: future,
        onCancel: () => cancelled = true,
      );
    }

    final previewCompleter = Completer<XppPagePreview?>();
    final completeCompleter = Completer<XppFile>();
    final messages = ReceivePort();
    final errors = ReceivePort();
    final exits = ReceivePort();

    final precomputedHash = rawFile.precomputedHash;
    final useParallelHash =
        precomputedHash == null && fileBytes.length >= 1024 * 1024;
    Isolate? parseIsolate;
    Isolate? hashIsolate;
    ReceivePort? hashMessages;
    ReceivePort? hashErrors;
    String? pendingHash;
    Object? hashError;
    StackTrace? hashStack;
    bool hashDone = !useParallelHash;
    XppFile? pendingFile;
    List<String> omittedAttachments = const [];
    final previewAttachments = <String, Uint8List>{};
    bool disposed = false;

    void cleanupPorts() {
      if (disposed) return;
      disposed = true;
      messages.close();
      errors.close();
      exits.close();
      hashMessages?.close();
      hashErrors?.close();
    }

    void failAll(Object error, StackTrace stackTrace) {
      parseIsolate?.kill(priority: Isolate.immediate);
      hashIsolate?.kill(priority: Isolate.immediate);
      cleanupPorts();
      if (!previewCompleter.isCompleted) previewCompleter.complete(null);
      if (!completeCompleter.isCompleted) {
        completeCompleter.completeError(error, stackTrace);
      }
    }

    void tryFinish() {
      final parsed = pendingFile;
      if (parsed == null || !hashDone) return;
      if (hashError != null) {
        failAll(hashError!, hashStack ?? StackTrace.current);
        return;
      }
      if (precomputedHash != null) {
        parsed.originHash = precomputedHash;
      } else if (useParallelHash) {
        parsed.originHash = pendingHash;
      }
      for (final name in omittedAttachments) {
        final bytes = previewAttachments[name];
        if (bytes != null && !parsed.pdfAttachments.containsKey(name)) {
          parsed.pdfAttachments[name] = bytes;
        }
      }
      _bindAttachments(parsed);
      cleanupPorts();
      if (!previewCompleter.isCompleted) previewCompleter.complete(null);
      if (!completeCompleter.isCompleted) completeCompleter.complete(parsed);
    }

    void cancel() {
      parseIsolate?.kill(priority: Isolate.immediate);
      hashIsolate?.kill(priority: Isolate.immediate);
      cleanupPorts();
      if (!previewCompleter.isCompleted) previewCompleter.complete(null);
      if (!completeCompleter.isCompleted) {
        completeCompleter.completeError(
          const ProgressiveOpenCancelledException(),
        );
      }
    }

    final handle = ProgressiveDocumentOpen._(
      preview: previewCompleter.future,
      complete: completeCompleter.future,
      onCancel: cancel,
    );

    messages.listen((dynamic raw) {
      if (handle.isCancelled || raw is! _ProgressiveMessage) return;
      switch (raw.kind) {
        case 'preview':
          final page = raw.previewPage;
          if (page == null || previewCompleter.isCompleted) return;
          final transferred = raw.previewAttachments;
          if (transferred != null) {
            previewAttachments.addAll(transferred);
          }
          _bindPageBackground(page, previewAttachments);
          previewCompleter.complete(
            XppPagePreview(
              page: page,
              title: title,
              attachments: Map.unmodifiable(previewAttachments),
            ),
          );
          break;
        case 'done':
          final file = raw.file;
          if (file == null) {
            failAll(
              const FormatException('Documento non valido'),
              StackTrace.current,
            );
            return;
          }
          pendingFile = file;
          omittedAttachments = raw.omittedAttachments ?? const [];
          tryFinish();
          break;
        case 'error':
          failAll(
            raw.error ?? const FormatException('Documento non valido'),
            raw.stackTrace ?? StackTrace.current,
          );
          break;
      }
    });

    errors.listen((dynamic err) {
      if (handle.isCancelled) return;
      final list = err is List ? err : null;
      failAll(
        list != null && list.isNotEmpty ? list[0] : StateError('$err'),
        list != null && list.length > 1 && list[1] is String
            ? StackTrace.fromString(list[1] as String)
            : StackTrace.current,
      );
    });

    exits.listen((_) {
      if (handle.isCancelled || disposed || pendingFile != null) return;
      failAll(
        const FormatException('Importazione interrotta'),
        StackTrace.current,
      );
    });

    if (useParallelHash) {
      hashMessages = ReceivePort();
      hashErrors = ReceivePort();
      hashMessages.listen((dynamic value) {
        if (handle.isCancelled) return;
        if (value is String) {
          pendingHash = value;
          hashDone = true;
          tryFinish();
        }
      });
      hashErrors.listen((dynamic err) {
        if (handle.isCancelled) return;
        final list = err is List ? err : null;
        hashError = list != null && list.isNotEmpty
            ? list[0]
            : StateError('$err');
        hashStack = list != null && list.length > 1 && list[1] is String
            ? StackTrace.fromString(list[1] as String)
            : StackTrace.current;
        hashDone = true;
        if (pendingFile != null) tryFinish();
      });
      final hashTransfer = TransferableTypedData.fromList([fileBytes]);
      unawaited(
        Isolate.spawn(_hashIsolateEntry, (
          hashMessages.sendPort,
          hashTransfer,
        ), onError: hashErrors.sendPort).then(
          (iso) {
            if (handle.isCancelled) {
              iso.kill(priority: Isolate.immediate);
            } else {
              hashIsolate = iso;
            }
          },
          onError: (Object error, StackTrace stackTrace) {
            if (handle.isCancelled) return;
            hashError = error;
            hashStack = stackTrace;
            hashDone = true;
            if (pendingFile != null) tryFinish();
          },
        ),
      );
    }

    final parseTransfer = TransferableTypedData.fromList([fileBytes]);
    unawaited(
      Isolate.spawn(
        _parseProgressiveEntry,
        (
          messages.sendPort,
          <String, Object?>{
            'title': title,
            'path': rawFile.path,
            'bytes': parseTransfer,
            'limits': limits,
            'skipHash': precomputedHash != null || useParallelHash,
            'emitPreview': emitPreview,
          },
        ),
        onError: errors.sendPort,
        onExit: exits.sendPort,
      ).then(
        (iso) {
          if (handle.isCancelled) {
            iso.kill(priority: Isolate.immediate);
          } else {
            parseIsolate = iso;
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          if (!handle.isCancelled) failAll(error, stackTrace);
        },
      ),
    );

    return handle;
  }

  static void _bindPageBackground(
    XppPage page,
    Map<String, Uint8List> attachments,
  ) {
    final background = page.background;
    if (background is XppBackgroundPdf) {
      page.background = XppBackgroundPdf(
        // Document names are opaque attachment keys, never local grants.
        onUnavailable: (name) async {
          final bytes = attachments[name];
          if (bytes == null) {
            throw StateError('Seleziona l’allegato di sfondo');
          }
          return FilePickerCross(bytes);
        },
        filename: background.filename,
        page: background.page,
      );
    } else if (background is XppBackgroundImage) {
      page.background = XppBackgroundImage(
        filename: background.filename,
        data: attachments[background.filename],
      );
    }
  }

  static void _bindAttachments(XppFile parsedFile) {
    for (final page in parsedFile.pages ?? <XppPage>[]) {
      _bindPageBackground(page, parsedFile.pdfAttachments);
    }
  }

  static void _hashIsolateEntry((SendPort, TransferableTypedData) args) {
    final (sendPort, data) = args;
    sendPort.send(_hashBytes(data));
  }

  static void _parseProgressiveEntry((SendPort, Map<String, Object?>) args) {
    final (sendPort, input) = args;
    try {
      final sentAttachments = <String>{};
      final emitPreview = input['emitPreview'] != false;
      final parsed = _parseFile(
        input,
        onFirstPage: emitPreview
            ? (page, attachments) {
                final bg = page.background;
                final needed = <String, Uint8List>{};
                String? name;
                if (bg is XppBackgroundPdf) {
                  name = bg.filename;
                } else if (bg is XppBackgroundImage) {
                  name = bg.filename;
                }
                if (name != null) {
                  final data = attachments[name];
                  // Wait for full parse if a legacy file places its attachment after page 1.
                  if (data == null) return false;
                  needed[name] = data;
                  sentAttachments.add(name);
                }
                sendPort.send(_ProgressiveMessage.preview(page, needed));
                return true;
              }
            : null,
      );
      final omitted = sentAttachments.toList(growable: false);
      for (final name in omitted) {
        parsed.pdfAttachments.remove(name);
      }
      // Isolate.exit transfers the entire XppFile graph in O(1) without
      // copying pages, strokes, or attachments across isolates.
      Isolate.exit(sendPort, _ProgressiveMessage.done(parsed, omitted));
    } catch (error, stackTrace) {
      Isolate.exit(sendPort, _ProgressiveMessage.error(error, stackTrace));
    }
  }

  static bool _hasPdfHeader(Uint8List bytes) =>
      bytes.length >= 5 &&
      bytes[0] == 0x25 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x44 &&
      bytes[3] == 0x46 &&
      bytes[4] == 0x2d;

  static String _hashBytes(Object payload) {
    final Uint8List bytes = payload is TransferableTypedData
        ? payload.materialize().asUint8List()
        : payload as Uint8List;
    return sha256.convert(bytes).toString();
  }

  static final _tokenPattern = RegExp(r'\S+');

  /// Parses whitespace-separated ASCII decimal numbers without allocating a
  /// substring per token or a [RegExpMatch] per coordinate. Falls back to
  /// [_tokenPattern] + [documentNumber] if any non-ASCII code unit is present.
  static void _parseStrokeWidths(String text, List<double> out, int maxCount) {
    final len = text.length;
    var i = 0;
    while (i < len) {
      var c = text.codeUnitAt(i);
      if (c > 0x7f) {
        for (final match in _tokenPattern.allMatches(text, i)) {
          if (out.length >= maxCount) {
            throw const FormatException('Troppi spessori nel tratto');
          }
          out.add(
            documentNumber(
              match.group(0),
              min: 0,
              max: DocumentLimits.maxWidth,
            ),
          );
        }
        return;
      }
      if (isAsciiWhitespace(c)) {
        i++;
        continue;
      }
      final start = i;
      i++;
      while (i < len) {
        c = text.codeUnitAt(i);
        if (c > 0x7f) {
          for (final match in _tokenPattern.allMatches(text, start)) {
            if (out.length >= maxCount) {
              throw const FormatException('Troppi spessori nel tratto');
            }
            out.add(
              documentNumber(
                match.group(0),
                min: 0,
                max: DocumentLimits.maxWidth,
              ),
            );
          }
          return;
        }
        if (isAsciiWhitespace(c)) break;
        i++;
      }
      if (out.length >= maxCount) {
        throw const FormatException('Troppi spessori nel tratto');
      }
      final value = parseAsciiDouble(text, start, i);
      if (value == null ||
          !value.isFinite ||
          value < 0 ||
          value > DocumentLimits.maxWidth) {
        throw const FormatException(
          'Dimensione o coordinata del documento non valida',
        );
      }
      out.add(value);
    }
  }

  /// Parses whitespace-separated x/y coordinate pairs directly into [out]
  /// without allocating a substring per number. Falls back to [_tokenPattern]
  /// if any non-ASCII code unit is present.
  static void _parseStrokePoints(
    String text,
    List<double> widths,
    double firstWidth,
    int widthCount,
    List<XppStrokePoint> out,
    DocumentImportBudget budget,
  ) {
    final len = text.length;
    var i = 0;
    var index = 0;
    var hasPendingX = false;
    var pendingX = 0.0;
    while (i < len) {
      var c = text.codeUnitAt(i);
      if (c > 0x7f) {
        for (final match in _tokenPattern.allMatches(text, i)) {
          final value = documentNumber(match.group(0));
          if (!hasPendingX) {
            pendingX = value;
            hasPendingX = true;
            continue;
          }
          hasPendingX = false;
          budget.points(1);
          if (index & 1023 == 0) budget.checkTime();
          out.add(
            XppStrokePoint(
              width: index < widthCount ? widths[index] : firstWidth,
              x: pendingX,
              y: value,
            ),
          );
          index++;
        }
        if (hasPendingX || out.isEmpty) {
          throw const FormatException('Coordinate incomplete');
        }
        return;
      }
      if (isAsciiWhitespace(c)) {
        i++;
        continue;
      }
      final start = i;
      i++;
      while (i < len) {
        c = text.codeUnitAt(i);
        if (c > 0x7f) {
          for (final match in _tokenPattern.allMatches(text, start)) {
            final value = documentNumber(match.group(0));
            if (!hasPendingX) {
              pendingX = value;
              hasPendingX = true;
              continue;
            }
            hasPendingX = false;
            budget.points(1);
            if (index & 1023 == 0) budget.checkTime();
            out.add(
              XppStrokePoint(
                width: index < widthCount ? widths[index] : firstWidth,
                x: pendingX,
                y: value,
              ),
            );
            index++;
          }
          if (hasPendingX || out.isEmpty) {
            throw const FormatException('Coordinate incomplete');
          }
          return;
        }
        if (isAsciiWhitespace(c)) break;
        i++;
      }
      final value = parseAsciiDouble(text, start, i);
      if (value == null ||
          !value.isFinite ||
          value < -DocumentLimits.maxCoordinate ||
          value > DocumentLimits.maxCoordinate) {
        throw const FormatException(
          'Dimensione o coordinata del documento non valida',
        );
      }
      if (!hasPendingX) {
        pendingX = value;
        hasPendingX = true;
        continue;
      }
      hasPendingX = false;
      budget.points(1);
      if (index & 1023 == 0) budget.checkTime();
      out.add(
        XppStrokePoint(
          width: index < widthCount ? widths[index] : firstWidth,
          x: pendingX,
          y: value,
        ),
      );
      index++;
    }
    if (hasPendingX || out.isEmpty) {
      throw const FormatException('Coordinate incomplete');
    }
  }

  static void _checkNumber(
    double number, {
    double min = -DocumentLimits.maxCoordinate,
    double max = DocumentLimits.maxCoordinate,
  }) {
    if (!number.isFinite || number < min || number > max) {
      throw const FormatException(
        'Dimensione o coordinata del documento non valida',
      );
    }
  }

  static XppFile _parseFile(
    Map<String, Object?> input, {
    bool Function(XppPage firstPage, Map<String, Uint8List> attachments)?
    onFirstPage,
  }) {
    final limits = input['limits'] as DocumentLimits;
    final rawPayload = input['bytes'];
    final Uint8List inputBytes = rawPayload is TransferableTypedData
        ? rawPayload.materialize().asUint8List()
        : rawPayload as Uint8List;
    final skipHash = input['skipHash'] == true;
    final budget = DocumentImportBudget(limits);
    final strokeWidths = <double>[];
    final strokePoints = <XppStrokePoint>[];
    final bytes = decodeBoundedGzip(
      inputBytes,
      maxInput: limits.compressedBytes,
      maxOutput: limits.xmlBytes,
    );
    final extracted = tryExtractLargeBase64FromXml(bytes, limits, budget);
    final fileText = utf8.decode(extracted?.strippedXmlBytes ?? bytes);
    final warnings = <String>[];
    void warn(String value) {
      if (warnings.contains(value)) return;
      if (warnings.length < 64)
        warnings.add(value);
      else if (!warnings.contains('Altri contenuti non supportati'))
        warnings.add('Altri contenuti non supportati');
    }

    String? rootDocumentId;
    String? rootTag;
    String? rootAutoPages;
    String? rootDefaultPaper;
    String? rootModifiedAt;
    Uint8List previewImage = kTransparentImage;
    final attachments = <String, Uint8List>{};
    final audioEntries =
        <({String id, int duration, String encoded, Uint8List? decoded})>[];
    final cardEntries = <({String raw, Object? decoded})>[];
    String? previousPdfFilename;
    final pages = <XppPage>[];
    var emittedFirstPage = false;
    var pdfOrdinal = 0;
    var audioOrdinal = 0;
    var imageOrdinal = 0;
    Uint8List? predecodedPdf;
    ExtractedAudioPayload? predecodedAudio;
    Uint8List? predecodedImage;

    // Streaming parser state (zero DOM allocations).
    var depth = 0;
    var textTargetDepth = 0;
    String? textFirst;
    StringBuffer? textBuffer;
    void appendText(String value) {
      if (value.isEmpty) return;
      if (textBuffer != null) {
        textBuffer!.write(value);
      } else if (textFirst == null) {
        textFirst = value;
      } else {
        textBuffer = StringBuffer(textFirst!)..write(value);
        textFirst = null;
      }
    }

    String takeText() {
      final result = textBuffer != null
          ? textBuffer!.toString()
          : (textFirst ?? '');
      textFirst = null;
      textBuffer = null;
      textTargetDepth = 0;
      return result;
    }

    // Current root-child state (depth 2).
    String? rootChildLocal;
    String? attachmentName;
    String? audioId;
    int audioDuration = 0;

    // Current page state (depth 2).
    XppPageSize? pageSize;
    bool pageInfinite = false;
    bool hasBackground = false;
    XppBackground? pageBackground;
    List<XppLayer>? pageLayers;

    // Current layer state (depth 3).
    List<XppContent>? layerContent;
    String? layerName;
    bool layerVisible = true;
    bool layerLocked = false;

    // Current layer content item state (depth 4).
    String? itemLocal;
    String? itemColorAttr;
    String? itemSizeAttr;
    String? itemFontAttr;
    String? itemXAttr;
    String? itemYAttr;
    String? itemLeftAttr;
    String? itemTopAttr;
    String? itemRightAttr;
    String? itemBottomAttr;
    String? itemTexTextAttr;
    XppStrokeTool? strokeTool;
    String? strokeWidthAttr;
    bool strokeIsShape = false;
    bool strokeSmooth = false;
    bool strokeWidthIsDiameter = false;
    String? strokeErasuresAttr;
    bool strokeHasAudio = false;
    String? strokeAudioId;
    String? strokeAudioStart;
    String? strokeAudioEnd;
    String? strokeAudioTimes;

    void finishRootChild() {
      switch (rootChildLocal) {
        case 'preview':
          previewImage = budget.media(
            takeText().trim(),
            invalidFallback: kTransparentImage,
          );
          break;
        case 'pdf-attachment':
          final name = attachmentName!;
          final fast = predecodedPdf;
          predecodedPdf = null;
          if (fast != null) {
            takeText();
            budget.addPredecodedMedia(fast.length);
            attachments[name] = fast;
          } else {
            attachments[name] = budget.media(takeText().trim());
          }
          attachmentName = null;
          break;
        case 'osipp-audio':
          final fast = predecodedAudio;
          predecodedAudio = null;
          if (fast != null) {
            takeText();
            budget.reserveOptionalMediaLength(fast.estimatedBytes);
            audioEntries.add((
              id: audioId ?? '',
              duration: audioDuration,
              encoded: '',
              decoded: fast.bytes,
            ));
          } else {
            final encoded = takeText().trim();
            // Count before optional decoder allocates the media a second time.
            budget.reserveOptionalMedia(encoded);
            audioEntries.add((
              id: audioId ?? '',
              duration: audioDuration,
              encoded: encoded,
              decoded: null,
            ));
          }
          audioId = null;
          audioDuration = 0;
          break;
        case 'osipp-flashcard':
          final raw = takeText();
          validateDocumentJsonText(raw);
          Object? json;
          try {
            json = jsonDecode(raw);
          } on FormatException {
            /* Optional corruption remains recoverable. */
          }
          if (json is Map) {
            for (final side in ['front', 'back']) {
              final value = json[side];
              if (value is Map && value['image'] is String) {
                budget.reserveOptionalMedia(value['image'] as String);
              }
            }
          }
          cardEntries.add((raw: raw, decoded: json));
          break;
        case 'page':
          final layers = pageLayers!;
          final page = XppPage(
            background: pageBackground,
            layers: layers.isEmpty ? [XppLayer.empty()] : layers,
            pageSize: pageSize,
            infinite: pageInfinite,
          );
          pages.add(page);
          if (!emittedFirstPage &&
              onFirstPage != null &&
              pages.length == 1 &&
              bytes.length >= 256 * 1024) {
            emittedFirstPage = onFirstPage(page, attachments);
          }
          pageLayers = null;
          pageBackground = null;
          pageSize = null;
          hasBackground = false;
          pageInfinite = false;
          break;
      }
      rootChildLocal = null;
    }

    void finishLayer() {
      final layers = pageLayers!;
      layers.add(
        XppLayer(
          content: layerContent!,
          name: layerName ?? 'Livello ${layers.length + 1}',
          visible: layerVisible,
          locked: layerLocked,
        ),
      );
      layerContent = null;
      layerName = null;
    }

    void finishItem() {
      final local = itemLocal;
      if (local == null) return;
      itemLocal = null;
      switch (local) {
        case 'image':
          final left = documentNumber(itemLeftAttr);
          final top = documentNumber(itemTopAttr);
          final right = documentNumber(itemRightAttr);
          final bottom = documentNumber(itemBottomAttr);
          if (right <= left || bottom <= top) {
            throw const FormatException('Rettangolo non valido');
          }
          final fast = predecodedImage;
          predecodedImage = null;
          final Uint8List data;
          if (fast != null) {
            takeText();
            budget.addPredecodedMedia(fast.length);
            data = fast;
          } else {
            data = budget.media(takeText().trim());
          }
          layerContent!.add(
            XppImage(
              data: data,
              topLeft: Offset(left, top),
              bottomRight: Offset(right, bottom),
            ),
          );
          break;
        case 'text':
          final color = parseColor(itemColorAttr);
          final text = takeText();
          layerContent!.add(
            XppText(
              color: color,
              text: text,
              size: XppPageSize.pt2mm(
                documentNumber(itemSizeAttr, min: 0.01, max: 1000),
              ),
              fontFamily: itemFontAttr,
              offset: Offset(
                documentNumber(itemXAttr),
                documentNumber(itemYAttr),
              ),
            ),
          );
          break;
        case 'teximage':
          // Older OSI formulas use right=bottom=0 for automatic text bounds.
          final left = documentNumber(itemLeftAttr);
          final top = documentNumber(itemTopAttr);
          var right = documentNumber(itemRightAttr);
          var bottom = documentNumber(itemBottomAttr);
          if (right == 0 && bottom == 0) {
            final length = (itemTexTextAttr ?? '').length;
            right = left + math.max(1, length) * 10;
            _checkNumber(right);
            bottom = top + 24;
            _checkNumber(bottom);
          }
          if (right <= left || bottom <= top) {
            throw const FormatException('Rettangolo della formula non valido');
          }
          layerContent!.add(
            XppTexImage(
              text: itemTexTextAttr!.trim(),
              color: parseColor(itemColorAttr!.trim()),
              topLeft: Offset(left, top),
              bottomRight: Offset(right, bottom),
            ),
          );
          break;
        case 'stroke':
          final tool = strokeTool!;
          final color = parseColor(itemColorAttr);
          strokeWidths.clear();
          _parseStrokeWidths(
            strokeWidthAttr ?? '',
            strokeWidths,
            limits.points - budget.pointCount + 1,
          );
          if (strokeWidths.isEmpty) {
            throw const FormatException('Spessore del tratto mancante');
          }
          final firstWidth = strokeWidths.first;
          final widthCount = strokeWidths.length;
          strokePoints.clear();
          _parseStrokePoints(
            takeText(),
            strokeWidths,
            firstWidth,
            widthCount,
            strokePoints,
            budget,
          );
          if (widthCount > strokePoints.length + 1) {
            throw const FormatException('Troppi spessori nel tratto');
          }
          final stroke =
              XppStroke.byTool(
                  tool: tool,
                  color: color,
                  points: strokePoints,
                  isShape: strokeIsShape,
                  smooth: strokeSmooth,
                  widthIsDiameter: strokeWidthIsDiameter,
                )
                ..audioLink = strokeHasAudio
                    ? StrokeAudioLink.decodeFields(
                        id: strokeAudioId ?? '',
                        startAttr: strokeAudioStart ?? '',
                        endAttr: strokeAudioEnd ?? '',
                        timesAttr: strokeAudioTimes ?? '',
                        pointCount: strokePoints.length,
                      )
                    : null
                ..erasures = strokeErasuresAttr != null
                    ? StrokeErasure.decode(strokeErasuresAttr)
                    : [];
          budget.points(stroke.erasures.length);
          for (final erasure in stroke.erasures) {
            _checkNumber(erasure.start.dx);
            _checkNumber(erasure.start.dy);
            _checkNumber(erasure.end.dx);
            _checkNumber(erasure.end.dy);
            _checkNumber(
              erasure.radius,
              min: 0.001,
              max: DocumentLimits.maxWidth,
            );
          }
          layerContent!.add(stroke);
          break;
      }
    }

    for (final event in budget.validatedEvents(fileText)) {
      if (event is XmlStartElementEvent) {
        depth++;
        final local = event.localName;
        final attrs = event.attributes;
        if (depth == 1) {
          String? version;
          var unsupported = false;
          for (var i = 0; i < attrs.length; i++) {
            final a = attrs[i];
            switch (a.name) {
              case 'creator':
                break;
              case 'fileversion':
                version = a.value;
                break;
              case 'osipp-id':
                rootDocumentId = a.value;
                break;
              case 'osipp-tag':
                rootTag = a.value;
                break;
              case 'osipp-auto-pages':
                rootAutoPages = a.value;
                break;
              case 'osipp-default-paper':
                rootDefaultPaper = a.value;
                break;
              case 'osipp-modified-at':
                rootModifiedAt = a.value;
                break;
              default:
                unsupported = true;
            }
          }
          if (unsupported) {
            warn('Attributi non supportati in $local');
          }
          if (version != null && version != '4') {
            warn('Versione Xournal non supportata: $version');
          }
        } else if (depth == 2) {
          switch (local) {
            case 'preview':
              rootChildLocal = 'preview';
              textFirst = null;
              textBuffer = null;
              textTargetDepth = 2;
              break;
            case 'pdf-attachment':
              String? name;
              for (var i = 0; i < attrs.length; i++) {
                final a = attrs[i];
                if (a.localName == 'name' && name == null) {
                  name = a.value;
                }
              }
              if (name == null ||
                  name.isEmpty ||
                  name.length > 4096 ||
                  attachments.containsKey(name)) {
                throw const FormatException('Allegato duplicato o senza nome');
              }
              rootChildLocal = 'pdf-attachment';
              attachmentName = name;
              predecodedPdf =
                  (!event.isSelfClosing &&
                      extracted != null &&
                      event.name == local)
                  ? extracted.pdfAttachments[pdfOrdinal++]
                  : null;
              textFirst = null;
              textBuffer = null;
              textTargetDepth = 2;
              break;
            case 'osipp-audio':
              audioId = null;
              audioDuration = 0;
              for (var i = 0; i < attrs.length; i++) {
                final a = attrs[i];
                if (a.localName == 'id' && audioId == null) {
                  audioId = a.value;
                } else if (a.localName == 'duration-ms') {
                  audioDuration = int.tryParse(a.value) ?? 0;
                }
              }
              rootChildLocal = 'osipp-audio';
              predecodedAudio =
                  (!event.isSelfClosing &&
                      extracted != null &&
                      event.name == local)
                  ? extracted.audioEntries[audioOrdinal++]
                  : null;
              textFirst = null;
              textBuffer = null;
              textTargetDepth = 2;
              break;
            case 'osipp-flashcard':
              rootChildLocal = 'osipp-flashcard';
              textFirst = null;
              textBuffer = null;
              textTargetDepth = 2;
              break;
            case 'page':
              String? widthAttr;
              String? heightAttr;
              var infinite = false;
              var unsupported = false;
              for (var i = 0; i < attrs.length; i++) {
                final a = attrs[i];
                switch (a.name) {
                  case 'width':
                    widthAttr = a.value;
                    break;
                  case 'height':
                    heightAttr = a.value;
                    break;
                  case 'osipp-infinite':
                    infinite = a.value == 'true';
                    break;
                  default:
                    unsupported = true;
                }
              }
              pageSize = XppPageSize(
                width: documentNumber(
                  widthAttr,
                  min: 0.01,
                  max: DocumentLimits.maxPageDimension,
                ),
                height: documentNumber(
                  heightAttr,
                  min: 0.01,
                  max: DocumentLimits.maxPageDimension,
                ),
              );
              if (unsupported) {
                warn('Attributi non supportati in $local');
              }
              pageInfinite = infinite;
              hasBackground = false;
              pageBackground = null;
              pageLayers = [];
              rootChildLocal = 'page';
              break;
            default:
              if (local != 'title') {
                warn('Elemento non supportato: $local');
              }
              rootChildLocal = null;
          }
          if (event.isSelfClosing && rootChildLocal != null) {
            finishRootChild();
          }
        } else if (depth == 3 && rootChildLocal == 'page') {
          if (local == 'background') {
            if (!hasBackground) {
              hasBackground = true;
              String? typeAttr;
              String? filenameAttr;
              String? pagenoAttr;
              String? styleAttr;
              String? colorAttr;
              String? templateAttr;
              var unsupported = false;
              for (var i = 0; i < attrs.length; i++) {
                final a = attrs[i];
                switch (a.name) {
                  case 'type':
                    typeAttr = a.value;
                    break;
                  case 'domain':
                    break;
                  case 'filename':
                    filenameAttr = a.value;
                    break;
                  case 'pageno':
                    pagenoAttr = a.value;
                    break;
                  case 'style':
                    styleAttr = a.value;
                    break;
                  case 'color':
                    colorAttr = a.value;
                    break;
                  case 'osipp-template':
                    templateAttr = a.value;
                    break;
                  default:
                    unsupported = true;
                }
              }
              if (unsupported) {
                warn('Attributi non supportati in $local');
              }
              switch (typeAttr) {
                case 'pixmap':
                  if (filenameAttr?.isNotEmpty != true) {
                    throw const FormatException('Sfondo senza riferimento');
                  }
                  pageBackground = XppBackgroundImage(filename: filenameAttr);
                  break;
                case 'pdf':
                  previousPdfFilename = filenameAttr ?? previousPdfFilename;
                  final pdfPage = int.tryParse(pagenoAttr ?? '');
                  if (pdfPage == null ||
                      pdfPage < 1 ||
                      pdfPage > limits.pages ||
                      previousPdfFilename == null) {
                    throw const FormatException(
                      'Riferimento alla pagina PDF non valido',
                    );
                  }
                  pageBackground = XppBackgroundPdf(
                    onUnavailable: _dummyOnUnavailable,
                    filename: previousPdfFilename,
                    page: pdfPage - 1,
                  );
                  break;
                case 'solid':
                  switch (styleAttr) {
                    case 'lined':
                      pageBackground = XppBackgroundSolidLined(
                        size: pageSize,
                        color: parseColor(colorAttr),
                      );
                      break;
                    case 'ruled':
                      pageBackground = XppBackgroundSolidRuled(
                        size: pageSize,
                        color: parseColor(colorAttr),
                      );
                      break;
                    case 'graph':
                      pageBackground = XppBackgroundSolidGraph(
                        size: pageSize,
                        color: parseColor(colorAttr),
                      );
                      break;
                    case 'plain':
                      pageBackground = XppBackgroundSolidPlain(
                        size: pageSize,
                        color: parseColor(colorAttr),
                      );
                      break;
                    case 'dotted':
                      pageBackground = XppBackgroundSolidDot(
                        size: pageSize,
                        color: parseColor(colorAttr),
                      );
                      break;
                    default:
                      warn('Stile di sfondo non supportato');
                      pageBackground = XppBackground.none;
                  }
                  break;
                default:
                  warn('Tipo di sfondo non supportato');
                  pageBackground = XppBackground.none;
                  break;
              }
              if (templateAttr == 'smith' &&
                  pageBackground is XppBackgroundSolid) {
                pageBackground = XppBackgroundSmith(
                  size: pageSize,
                  color: (pageBackground as XppBackgroundSolid).color,
                );
              }
            }
          } else if (local == 'layer') {
            var unsupported = false;
            layerName = null;
            layerVisible = true;
            layerLocked = false;
            for (var i = 0; i < attrs.length; i++) {
              final a = attrs[i];
              switch (a.name) {
                case 'name':
                  layerName = a.value;
                  break;
                case 'osipp-visible':
                  layerVisible = a.value != 'false';
                  break;
                case 'osipp-locked':
                  layerLocked = a.value == 'true';
                  break;
                default:
                  unsupported = true;
              }
            }
            if (unsupported) {
              warn('Attributi non supportati in $local');
            }
            layerContent = <XppContent>[];
            if (event.isSelfClosing) {
              finishLayer();
            }
          } else {
            warn('Elemento della pagina non supportato: $local');
          }
        } else if (depth == 4 && layerContent != null) {
          var unsupported = false;
          switch (local) {
            case 'stroke':
              String? toolAttr;
              itemColorAttr = null;
              strokeWidthAttr = null;
              strokeIsShape = false;
              strokeSmooth = false;
              strokeWidthIsDiameter = false;
              strokeErasuresAttr = null;
              strokeHasAudio = false;
              strokeAudioId = null;
              strokeAudioStart = null;
              strokeAudioEnd = null;
              strokeAudioTimes = null;
              for (var i = 0; i < attrs.length; i++) {
                final a = attrs[i];
                switch (a.name) {
                  case 'tool':
                    toolAttr = a.value;
                    break;
                  case 'color':
                    itemColorAttr = a.value;
                    break;
                  case 'width':
                    strokeWidthAttr = a.value;
                    break;
                  case 'osipp-shape':
                    strokeIsShape = a.value == 'true';
                    break;
                  case 'osipp-smooth':
                    strokeSmooth = a.value == 'true';
                    break;
                  case 'osipp-width':
                    strokeWidthIsDiameter = a.value == 'diameter';
                    break;
                  case 'osipp-erasures':
                    strokeErasuresAttr = a.value;
                    break;
                  case 'osipp-audio-id':
                    strokeHasAudio = true;
                    strokeAudioId = a.value;
                    break;
                  case 'osipp-audio-start':
                    strokeHasAudio = true;
                    strokeAudioStart = a.value;
                    break;
                  case 'osipp-audio-end':
                    strokeHasAudio = true;
                    strokeAudioEnd = a.value;
                    break;
                  case 'osipp-audio-times':
                    strokeHasAudio = true;
                    strokeAudioTimes = a.value;
                    break;
                  default:
                    unsupported = true;
                }
              }
              if (unsupported) {
                warn('Attributi non supportati in $local');
              }
              if (event.name != local) {
                itemLocal = null;
                break;
              }
              if (toolAttr == 'pen') {
                strokeTool = XppStrokeTool.PEN;
              } else if (toolAttr == 'highlighter') {
                strokeTool = XppStrokeTool.HIGHLIGHTER;
              } else if (toolAttr == 'eraser') {
                warn('Cancellatura whiteout non supportata');
                itemLocal = null;
                break;
              } else {
                warn('Strumento del tratto non supportato');
                itemLocal = null;
                break;
              }
              itemLocal = 'stroke';
              textFirst = null;
              textBuffer = null;
              textTargetDepth = 4;
              break;
            case 'text':
              itemColorAttr = null;
              itemSizeAttr = null;
              itemFontAttr = null;
              itemXAttr = null;
              itemYAttr = null;
              for (var i = 0; i < attrs.length; i++) {
                final a = attrs[i];
                switch (a.name) {
                  case 'color':
                    itemColorAttr = a.value;
                    break;
                  case 'size':
                    itemSizeAttr = a.value;
                    break;
                  case 'font':
                    itemFontAttr = a.value;
                    break;
                  case 'x':
                    itemXAttr = a.value;
                    break;
                  case 'y':
                    itemYAttr = a.value;
                    break;
                  default:
                    unsupported = true;
                }
              }
              if (unsupported) {
                warn('Attributi non supportati in $local');
              }
              if (event.name != local) {
                itemLocal = null;
                break;
              }
              itemLocal = 'text';
              textFirst = null;
              textBuffer = null;
              textTargetDepth = 4;
              break;
            case 'image':
              itemLeftAttr = null;
              itemTopAttr = null;
              itemRightAttr = null;
              itemBottomAttr = null;
              for (var i = 0; i < attrs.length; i++) {
                final a = attrs[i];
                switch (a.name) {
                  case 'left':
                    itemLeftAttr = a.value;
                    break;
                  case 'top':
                    itemTopAttr = a.value;
                    break;
                  case 'right':
                    itemRightAttr = a.value;
                    break;
                  case 'bottom':
                    itemBottomAttr = a.value;
                    break;
                  default:
                    unsupported = true;
                }
              }
              if (unsupported) {
                warn('Attributi non supportati in $local');
              }
              if (event.name != local) {
                itemLocal = null;
                break;
              }
              itemLocal = 'image';
              predecodedImage = (!event.isSelfClosing && extracted != null)
                  ? extracted.images[imageOrdinal++]
                  : null;
              textFirst = null;
              textBuffer = null;
              textTargetDepth = 4;
              break;
            case 'teximage':
              itemTexTextAttr = null;
              itemColorAttr = null;
              itemLeftAttr = null;
              itemTopAttr = null;
              itemRightAttr = null;
              itemBottomAttr = null;
              for (var i = 0; i < attrs.length; i++) {
                final a = attrs[i];
                switch (a.name) {
                  case 'text':
                    itemTexTextAttr = a.value;
                    break;
                  case 'color':
                    itemColorAttr = a.value;
                    break;
                  case 'left':
                    itemLeftAttr = a.value;
                    break;
                  case 'top':
                    itemTopAttr = a.value;
                    break;
                  case 'right':
                    itemRightAttr = a.value;
                    break;
                  case 'bottom':
                    itemBottomAttr = a.value;
                    break;
                  default:
                    unsupported = true;
                }
              }
              if (unsupported) {
                warn('Attributi non supportati in $local');
              }
              if (event.name != local) {
                itemLocal = null;
                break;
              }
              itemLocal = 'teximage';
              break;
            default:
              if (attrs.isNotEmpty) {
                warn('Attributi non supportati in $local');
              }
              warn('Contenuto del livello non supportato: $local');
              itemLocal = null;
          }
          if (event.isSelfClosing && itemLocal != null) {
            finishItem();
          }
        }
        if (event.isSelfClosing) {
          depth--;
        }
      } else if (event is XmlEndElementEvent) {
        if (depth == 4 && itemLocal != null) {
          finishItem();
        } else if (depth == 3 && layerContent != null) {
          finishLayer();
        } else if (depth == 2 && rootChildLocal != null) {
          finishRootChild();
        }
        depth--;
      } else if (textTargetDepth > 0 && depth >= textTargetDepth) {
        if (event is XmlTextEvent) {
          appendText(event.value);
        } else if (event is XmlCDATAEvent) {
          appendText(event.value);
        }
      }
    }

    if (pages.isEmpty) throw const FormatException('Documento senza pagine');
    PaperSettings? defaultPaper;
    if (rootDefaultPaper != null) {
      try {
        if (rootDefaultPaper.length <= 1024) {
          defaultPaper = PaperSettings.fromMap(jsonDecode(rootDefaultPaper));
        }
      } catch (_) {}
      if (defaultPaper == null) warn('Modello pagina predefinito non valido');
    }
    final cards = NoteFlashcard.decodeEntries(cardEntries, warnings: warnings);
    final recordings = <String, NoteRecording>{};
    var audioTotal = 0;
    for (final entry in audioEntries) {
      final NoteRecording? decoded;
      final fast = entry.decoded;
      if (fast != null) {
        if (!validAudioId(entry.id) ||
            entry.duration <= 0 ||
            entry.duration > maxRecordingMs + 5000 ||
            fast.isEmpty ||
            fast.length > maxRecordingBytes ||
            audioTotal + fast.length > maxAudioBytes) {
          decoded = null;
        } else {
          decoded = NoteRecording(entry.id, entry.duration, fast);
        }
      } else {
        decoded = NoteRecording.decodeEntry(
          entry.id,
          entry.duration,
          entry.encoded,
          audioTotal,
        );
      }
      if (decoded == null || recordings.containsKey(entry.id)) continue;
      audioTotal += decoded.bytes.length;
      recordings[entry.id] = decoded;
    }
    if (recordings.length != audioEntries.length)
      warn('Audio recuperato solo parzialmente');
    return XppFile(
        documentId: rootDocumentId,
        defaultPaper: defaultPaper,
        tag: rootTag,
        autoGeneratePages:
            rootAutoPages == 'true' ||
            (rootAutoPages == null &&
                !pages.any((p) => p.background is XppBackgroundPdf)),
        modifiedAt: DateTime.tryParse(rootModifiedAt ?? ''),
        title: input['title'] as String,
        previewImage: previewImage,
        pages: pages,
        sourcePath: input['path'] as String?,
        pdfAttachments: attachments,
        flashcards: cards,
        recordings: recordings,
        importWarnings: warnings.toSet().toList(),
        originHash: skipHash ? null : sha256.convert(inputBytes).toString(),
      )
      ..importedXmlBytes = bytes.length
      ..importedMediaBytes = budget.mediaBytes
      ..importedNodes = budget.nodeCount
      ..importedPoints = budget.pointCount
      ..importedPages = budget.pageCount
      ..importedLayers = budget.layerCount;
  }

  Uint8List? previewImage;
  @required
  List<XppPage>? pages;
  String? title;
  String? sourcePath;
  final Map<String, Uint8List> pdfAttachments;
  final Map<String, NoteRecording> recordings;
  final Map<String, NoteFlashcard> flashcards;

  /// Only call with bytes returned by an explicit picker. No path is followed.
  void attachSelectedBackground(String reference, FilePickerCross selected) {
    final data = selected.toUint8List();
    final total = pdfAttachments.entries
        .where((e) => e.key != reference)
        .fold<int>(data.length, (sum, e) => sum + e.value.length);
    if (total > DocumentLimits.standard.mediaBytes) {
      throw StateError('Allegati troppo grandi');
    }
    pdfAttachments[reference] = data;
    for (final page in pages ?? <XppPage>[]) {
      if (page.background case XppBackgroundImage image
          when image.filename == reference) {
        page.background = XppBackgroundImage(filename: reference, data: data);
      }
    }
  }

  static String titleFromPath(String? path) {
    final normalized = (path ?? '').replaceAll('\\', '/');
    final name = normalized.substring(normalized.lastIndexOf('/') + 1);
    final dot = name.lastIndexOf('.');
    final title = dot > 0 ? name.substring(0, dot) : name;
    return title.isEmpty ? 'Documento' : title;
  }

  String get suggestedFileName {
    final safe = (title ?? 'Documento')
        .replaceAll(_safeFileNamePattern, '_')
        .trim();
    return '${safe.isEmpty ? 'Documento' : safe}.xopp';
  }

  XmlElement _xmlSkeleton() => XmlElement(
    XmlName('xournal'),
    [
      XmlAttribute(XmlName('creator'), AppBrand.name),
      XmlAttribute(XmlName('fileversion'), '4'),
      XmlAttribute(XmlName('osipp-id'), documentId),
      XmlAttribute(XmlName('osipp-auto-pages'), '$autoGeneratePages'),
      XmlAttribute(
        XmlName('osipp-default-paper'),
        jsonEncode(defaultPaper.toMap()),
      ),
      if (tag != null) XmlAttribute(XmlName('osipp-tag'), tag!),
      if (modifiedAt != null)
        XmlAttribute(
          XmlName('osipp-modified-at'),
          modifiedAt!.toUtc().toIso8601String(),
        ),
    ],
    [
      XmlElement(XmlName('title'), const [], [
        XmlText(
          'Xournal document - see http://math.mit.edu/~auroux/software/xournal/',
        ),
      ]),
      XmlElement(XmlName('preview'), const [], [
        XmlText(base64Encode(previewImage ?? kTransparentImage)),
      ]),
    ],
  );

  XmlDocument toXmlDocument() {
    validateSaveLimits();
    FlashcardLimits.validate(flashcards.values);
    final root = _xmlSkeleton();
    root.children.addAll([
      ...pdfAttachments.entries.map(
        (entry) => XmlElement(
          XmlName('pdf-attachment'),
          [XmlAttribute(XmlName('name'), entry.key)],
          [XmlText(base64Encode(entry.value))],
        ),
      ),
      ...recordings.values.map((e) => e.toXml()),
      ...flashcards.values.map((e) => e.toXml()),
      ...pages!.map((e) => e.toXmlElement()),
    ]);
    return XmlDocument([root]);
  }

  Iterable<String> _xmlChunks() sync* {
    validateSaveLimits();
    FlashcardLimits.validate(flashcards.values);
    yield '<?xml version="1.0" standalone="no"?>\n';
    final header = _xmlSkeleton().toXmlString();
    yield header.substring(0, header.length - '</xournal>'.length);
    for (final entry in pdfAttachments.entries) {
      final tag = XmlElement(XmlName('pdf-attachment'), [
        XmlAttribute(XmlName('name'), entry.key),
      ]).toXmlString();
      yield '${tag.substring(0, tag.length - 2)}>';
      // A multiple of three ensures concatenated base64 chunks are identical
      // to encoding the entire attachment, without a giant temporary string.
      for (var offset = 0; offset < entry.value.length; offset += 48 * 1024) {
        final end = (offset + 48 * 1024).clamp(0, entry.value.length);
        yield base64Encode(Uint8List.sublistView(entry.value, offset, end));
      }
      yield '</pdf-attachment>';
    }
    for (final recording in recordings.values) {
      yield recording.toXml().toXmlString();
    }
    for (final card in flashcards.values) {
      yield card.toXml().toXmlString();
    }
    final strokeBuffer = StringBuffer();
    for (final page in pages!) {
      final pageTag = page.toXmlElement(includeChildren: false).toXmlString();
      if ((page.background == null || page.background == XppBackground.none) &&
          page.layers!.isEmpty) {
        yield pageTag;
        continue;
      }
      yield '${pageTag.substring(0, pageTag.length - 2)}>';
      if (page.background != null && page.background != XppBackground.none) {
        yield page.background!.toXmlElement().toXmlString();
      }
      for (final layer in page.layers!) {
        final layerTag = layer
            .toXmlElement(includeChildren: false)
            .toXmlString();
        final contents = (layer.content ?? []).whereType<XppContent>();
        if (contents.isEmpty) {
          yield layerTag;
          continue;
        }
        yield '${layerTag.substring(0, layerTag.length - 2)}>';
        for (final content in contents) {
          if (content is XppStroke) {
            strokeBuffer.clear();
            content.writeXml(strokeBuffer);
            yield strokeBuffer.toString();
          } else {
            yield content.toXmlElement().toXmlString();
          }
        }
        yield '</layer>';
      }
      yield '</page>';
    }
    yield '</xournal>';
  }

  void validateSaveLimits() {
    if (pages == null ||
        pages!.isEmpty ||
        pages!.length > DocumentLimits.standard.pages)
      throw const FormatException('Numero di pagine non valido');
    var points = 0,
        layers = 0,
        nodes = pages!.length + 1,
        media = previewImage?.length ?? 0;
    for (final bytes in pdfAttachments.values) {
      media += bytes.length;
    }
    for (final recording in recordings.values) {
      media += recording.bytes.length;
    }
    for (final card in flashcards.values) {
      media += (card.front.image?.length ?? 0) + (card.back.image?.length ?? 0);
    }
    for (final page in pages!) {
      layers += page.layers?.length ?? 0;
      nodes += 1 + (page.layers?.length ?? 0);
      for (final content
          in page.layers?.expand((l) => l.content ?? <XppContent?>[]) ??
              <XppContent?>[]) {
        nodes += 1;
        if (content is XppStroke)
          nodes +=
              content.erasures.length + (content.audioLink == null ? 0 : 1);
        if (content is XppStroke)
          points += (content.points?.length ?? 0) + content.erasures.length;
        if (content is XppImage) media += content.data?.length ?? 0;
      }
    }
    if (nodes > DocumentLimits.standard.nodes ||
        points > DocumentLimits.standard.points ||
        layers > DocumentLimits.standard.layers ||
        media > DocumentLimits.standard.mediaBytes)
      throw const FormatException(
        'Il documento supera i limiti di salvataggio e riapertura',
      );
  }

  String toXmlString() {
    return '<?xml version="1.0" standalone="no"?>\n' +
        toXmlDocument().toXmlString();
  }

  Uint8List? toUint8List() {
    return compression.compressXml(_xmlChunks());
  }

  FilePickerCross toFilePickerCross({String? filePath}) {
    Uint8List bytes = toUint8List()!;
    return FilePickerCross(
      bytes,
      type: FileTypeCross.custom,
      fileExtension: 'xopp',
      path: filePath,
    );
  }

  /// Keep decoded images and UI callbacks out of the isolate message.
  XppFile snapshot() {
    return XppFile(
      documentId: documentId,
      localId: localId,
      originHash: originHash,
      importWarnings: List.of(importWarnings),
      modifiedAt: modifiedAt,
      tag: tag,
      autoGeneratePages: autoGeneratePages,
      defaultPaper: defaultPaper,
      sourcePath: sourcePath,
      title: title,
      previewImage: previewImage,
      pdfAttachments: Map.of(pdfAttachments),
      recordings: Map.of(recordings),
      flashcards: Map.of(flashcards),
      pages: pages?.map((page) {
        final background = page.background;
        return XppPage(
          infinite: page.infinite,
          pageSize: page.pageSize,
          background: background is XppBackgroundPdf
              ? XppBackgroundPdf(
                  onUnavailable: _dummyOnUnavailable,
                  page: background.page,
                  filename: background.filename,
                )
              : background,
          layers: page.layers
              ?.map(
                (layer) => XppLayer(
                  name: layer.name,
                  visible: layer.visible,
                  locked: layer.locked,
                  content: layer.content
                      ?.whereType<XppContent>()
                      .map(cloneContent)
                      .toList(),
                ),
              )
              .toList(),
        );
      }).toList(),
    );
  }

  Future<Uint8List> toUint8ListAsync() => snapshot().serializeSnapshotAsync();

  /// Call on a frozen snapshot; avoids cloning the whole document a second time
  /// when attaching a thumbnail before serialization.
  Future<Uint8List> serializeSnapshotAsync() => compute(_serializeFile, this);

  static Uint8List _serializeFile(XppFile file) => file.toUint8List()!;

  Future<FilePickerCross> toFilePickerCrossAsync({String? filePath}) async =>
      FilePickerCross(
        await toUint8ListAsync(),
        type: FileTypeCross.custom,
        fileExtension: 'xopp',
        path: filePath,
      );
}

Color parseColor(String? colorString) {
  Color color = Colors.black;
  if (colorString != null) {
    switch (colorString) {
      case "black":
        break;
      case "blue":
        color = Colors.blue;
        break;
      case "red":
        color = Colors.red;
        break;
      case "green":
        color = Colors.green;
        break;
      case "gray":
      case "grey":
        color = Colors.grey;
        break;
      case "lightblue":
        color = Colors.lightBlue;
        break;
      case "lightgreen":
        color = Colors.lightGreen;
        break;
      case "magenta":
        color = Colors.purpleAccent;
        break;
      case "orange":
        color = Colors.orange;
        break;
      case "yellow":
        color = Colors.yellow;
        break;
      case "white":
        color = Colors.white;
        break;
      default:
        color = HexColor(colorString);
        break;
    }
  }
  return color;
}
