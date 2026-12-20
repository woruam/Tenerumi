import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:xournalpp/controllers/canvas_controller.dart';
import 'package:xournalpp/widgets/botanical_palette.dart';

import 'layers_panel.dart';
import 'add_page_button.dart';
import 'expand_page_dialog.dart';

class DocumentNavigator extends StatelessWidget {
  final CanvasController controller;
  final VoidCallback onClose;
  const DocumentNavigator({
    super.key,
    required this.controller,
    required this.onClose,
  });
  @override
  Widget build(BuildContext context) {
    final palette = BotanicalPalette.of(context);
    return DefaultTabController(
      length: 2,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: palette.border)),
          boxShadow: [
            BoxShadow(
              color: palette.isDark
                  ? const Color(0x44000000)
                  : const Color(0x1418281B),
              blurRadius: 12,
              offset: const Offset(-2, 0),
            ),
          ],
        ),
        child: Material(
          color: palette.surface,
          elevation: 0,
          child: Column(
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  color: palette.background,
                  border: Border(bottom: BorderSide(color: palette.divider)),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: TabBar(
                        labelColor: palette.accent,
                        unselectedLabelColor: palette.inkMuted,
                        indicatorColor: palette.accent,
                        dividerColor: Colors.transparent,
                        tabs: const [
                          Tab(text: 'Livelli'),
                          Tab(text: 'Pagine'),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Chiudi pannello',
                      onPressed: onClose,
                      icon: Icon(Icons.close, color: palette.inkMuted),
                    ),
                    AddPageButton(controller: controller),
                  ],
                ),
              ),
              Expanded(
                child: TabBarView(
                  children: [
                    LayersPanel(controller: controller),
                    AnimatedBuilder(
                      animation: controller,
                      builder: (context, _) => ListView.builder(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        itemCount: controller.file?.pages?.length ?? 0,
                        itemBuilder: (context, index) => PageThumbnail(
                          key: ObjectKey(controller.file!.pages![index]),
                          controller: controller,
                          index: index,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Only mounted rows render; debounce edits and release each thumbnail with its row.
class PageThumbnail extends StatefulWidget {
  final CanvasController controller;
  final int index;
  const PageThumbnail({
    super.key,
    required this.controller,
    required this.index,
  });
  @override
  State<PageThumbnail> createState() => _PageThumbnailState();
}

class _PageThumbnailState extends State<PageThumbnail> {
  Timer? _timer;
  Uint8List? _bytes;
  bool _busy = false, _again = false;
  int _generation = 0;
  int _revision = -1;
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_schedule);
    _schedule();
  }

  @override
  void didUpdateWidget(PageThumbnail old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_schedule);
      widget.controller.addListener(_schedule);
    }
    if (old.index != widget.index || old.controller != widget.controller) {
      _generation++;
      _revision = -1;
      _schedule();
    }
  }

  void _schedule() {
    if (_bytes != null && _revision == widget.controller.pluginRevision) return;
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 650), _render);
  }

  void _release(Uint8List? bytes) {
    if (bytes != null)
      unawaited(
        ResizeImage.resizeIfNeeded(180, null, MemoryImage(bytes)).evict(),
      );
  }

  Future<void> _render() async {
    if (_busy) {
      _again = true;
      return;
    }
    _busy = true;
    final generation = _generation;
    final revision = widget.controller.pluginRevision;
    try {
      final bytes = await widget.controller.buildPageThumbnail(widget.index);
      if (mounted && generation == _generation)
        setState(() {
          _release(_bytes);
          _bytes = bytes;
          _revision = revision;
        });
    } catch (_) {
      /* Keep the last usable preview; no unhandled PDF error. */
    } finally {
      _busy = false;
      if (mounted && _again) {
        _again = false;
        _schedule();
      }
    }
  }

  @override
  void dispose() {
    _generation++;
    _release(_bytes);
    _bytes = null;
    _timer?.cancel();
    widget.controller.removeListener(_schedule);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = BotanicalPalette.of(context);
    final bool selected = widget.controller.activePageIndex == widget.index;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: Material(
        color: selected ? palette.chipSelectedBg : palette.surfaceRaised,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => widget.controller.goToPage(widget.index),
          borderRadius: BorderRadius.circular(12),
          child: Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: selected ? palette.accent : palette.border,
                width: selected ? 2 : 1,
              ),
            ),
            child: Column(
              children: [
                SizedBox(
                  height: 165,
                  child: _bytes == null
                      ? Center(
                          child: Icon(
                            Icons.description_outlined,
                            color: palette.inkMuted,
                          ),
                        )
                      : DecoratedBox(
                          decoration: BoxDecoration(
                            color: Colors.white,
                            border: Border.all(color: palette.thumbnailBorder),
                          ),
                          child: Image.memory(
                            _bytes!,
                            cacheWidth: 180,
                            gaplessPlayback: true,
                          ),
                        ),
                ),
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      'Pagina ${widget.index + 1}',
                      style: TextStyle(
                        color: selected ? palette.ink : palette.inkMuted,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w400,
                      ),
                    ),
                    const SizedBox(width: 6),
                    IconButton(
                      icon: Icon(
                        Icons.aspect_ratio_outlined,
                        size: 16,
                        color: selected ? palette.accent : palette.inkMuted,
                      ),
                      tooltip: 'Espandi pagina ${widget.index + 1}',
                      padding: const EdgeInsets.all(4),
                      constraints: const BoxConstraints(),
                      onPressed: () => showExpandPageDialog(
                        context,
                        widget.controller,
                        widget.index,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
