import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:transparent_image/transparent_image.dart';
import 'package:xournalpp/src/decoded_image_cache.dart';

Future<ui.Image> decoded(
  WidgetTester tester,
  DecodedImageCache cache,
  Uint8List bytes,
) async {
  ui.Image? image;
  await tester.runAsync(() async {
    for (var attempt = 0; attempt < 100; attempt++) {
      image = cache.lookup(bytes);
      if (image != null) return;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  });
  expect(image, isNotNull);
  return image!;
}

void main() {
  testWidgets(
    'retention tracks byte identity and mutations without losing shared images',
    (tester) async {
      final cache = DecodedImageCache(maxEntries: 2);
      addTearDown(cache.dispose);
      final first = Uint8List.fromList(kTransparentImage);
      final replacement = Uint8List.fromList(kTransparentImage);
      final sources = [first];
      final owner = Object(), other = Object();
      cache.retain(owner, sources);
      final firstImage = await decoded(tester, cache, first);
      cache.retain(other, [first]);
      cache.retain(owner, sources);
      expect(cache.lookup(first), same(firstImage));

      sources[0] = replacement;
      cache.retain(owner, sources);
      final replacementImage = await decoded(tester, cache, replacement);
      expect(cache.entryCount, 2);
      cache.release(other);
      expect(firstImage.debugDisposed, isTrue);
      expect(replacementImage.debugDisposed, isFalse);
      expect(cache.entryCount, 1);
      cache.retain(owner, sources);
      expect(cache.lookup(replacement), same(replacementImage));

      cache.clear();
      expect(replacementImage.debugDisposed, isTrue);
      cache.retain(owner, sources);
      final reloaded = await decoded(tester, cache, replacement);
      expect(reloaded.debugDisposed, isFalse);
      cache.release(owner);
      expect(reloaded.debugDisposed, isTrue);
      expect(cache.byteCount, 0);
      await tester.pump();
    },
  );

  testWidgets('pending decode survives changed owners with bounded resources', (
    tester,
  ) async {
    final cache = DecodedImageCache(maxBytes: 8, maxEntries: 2);
    addTearDown(cache.dispose);
    final first = Uint8List.fromList(kTransparentImage);
    final second = Uint8List.fromList(kTransparentImage);
    final owner = Object();
    cache.retain(owner, [first]);
    cache.lookup(first);
    cache.retain(owner, [first, second]);
    final firstImage = await decoded(tester, cache, first);
    final secondImage = await decoded(tester, cache, second);
    cache.retain(owner, [first, second]);
    await tester.pump();
    expect(cache.lookup(first), same(firstImage));
    expect(cache.lookup(second), same(secondImage));
    expect(cache.byteCount, lessThanOrEqualTo(8));
    cache.release(owner);
    expect(firstImage.debugDisposed, isTrue);
    expect(secondImage.debugDisposed, isTrue);
    expect(cache.byteCount, 0);
  });

  testWidgets('retention consumes each source iterable only once', (
    tester,
  ) async {
    final cache = DecodedImageCache();
    addTearDown(cache.dispose);
    final bytes = Uint8List.fromList(kTransparentImage);
    final owner = Object();
    Iterable<Uint8List> once() {
      var iterations = 0;
      return Iterable.generate(1, (_) {
        if (++iterations > 1) throw StateError('Iterable consumed twice');
        return bytes;
      });
    }

    cache.retain(owner, once());
    final image = await decoded(tester, cache, bytes);
    cache.retain(owner, once());
    expect(cache.lookup(bytes), same(image));
    cache.release(owner);
    expect(image.debugDisposed, isTrue);
  });

  testWidgets(
    'many small thumbnails do not evict or flicker a larger image within budget',
    (tester) async {
      // Encode a real 10x10 PNG (400 B decoded RGBA) and pair it with 12 x 1x1
      // thumbnails (48 B). With maxBytes = 600, naive 600 / 13 = 46 B would
      // evict the 400 B image, while water-filling leaves 552 B available.
      late Uint8List largeBytes;
      await tester.runAsync(() async {
        final rec = ui.PictureRecorder();
        final c = ui.Canvas(rec);
        c.drawRect(
          const ui.Rect.fromLTWH(0, 0, 10, 10),
          ui.Paint()..color = const ui.Color(0xFF21583B),
        );
        final pic = rec.endRecording();
        final img = await pic.toImage(10, 10);
        final bd = await img.toByteData(format: ui.ImageByteFormat.png);
        largeBytes = bd!.buffer.asUint8List();
        img.dispose();
        pic.dispose();
      });

      final cache = DecodedImageCache(maxBytes: 600, maxEntries: 32);
      addTearDown(cache.dispose);
      final largeOwner = Object();
      cache.retain(largeOwner, [largeBytes]);
      final largeImage = await decoded(tester, cache, largeBytes);
      expect(largeImage.width * largeImage.height * 4, 400);

      final thumbs = List.generate(
        12,
        (_) => Uint8List.fromList(kTransparentImage),
      );
      final thumbOwner = Object();
      cache.retain(thumbOwner, thumbs);
      for (final t in thumbs) {
        await decoded(tester, cache, t);
      }
      // Re-retaining with many small sources must not dispose the large entry
      // or notify listeners to flicker back to a placeholder.
      var notifications = 0;
      cache.addListener(() => notifications++);
      cache.retain(largeOwner, [largeBytes]);
      await tester.pump();
      expect(largeImage.debugDisposed, isFalse);
      expect(cache.lookup(largeBytes), same(largeImage));
      expect(notifications, 0);

      cache.release(thumbOwner);
      cache.release(largeOwner);
      await tester.pump();
    },
  );
}
