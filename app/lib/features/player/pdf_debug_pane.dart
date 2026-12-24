import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../core/pdf/native_pdf_page_renderer.dart';
import '../../core/pdf/pdf_word_layout.dart';

/// Renders the source PDF page fitted to the available screen area with a live
/// word-by-word karaoke highlight overlay directly on top of the PDF text.
/// Supports both 50/50 split comparison and 100% full-screen PDF karaoke mode.
class PdfDebugPane extends StatefulWidget {
  const PdfDebugPane({
    super.key,
    required this.pdfPath,
    required this.syncedPageNumber,
    required this.activeBatchIndex,
    required this.renderer,
    required this.wordLayoutExtractor,
    this.spokenWords = const [],
    this.activeWordIndex = 0,
    this.isFullPdfMode = false,
    this.onToggleFullPdfMode,
  });

  final String pdfPath;
  final int syncedPageNumber; // 1-based
  final int activeBatchIndex;
  final PdfPageRenderer renderer;
  final PdfWordLayoutExtractor wordLayoutExtractor;
  final List<String> spokenWords;
  final int activeWordIndex;
  final bool isFullPdfMode;
  final VoidCallback? onToggleFullPdfMode;

  @override
  State<PdfDebugPane> createState() => _PdfDebugPaneState();
}

class _PdfDebugPaneState extends State<PdfDebugPane> {
  Uint8List? _pageBytes;
  PdfPageWordLayout? _wordLayout;
  int _pageCount = 0;
  int? _manualPageOverride;
  bool _loading = true;
  String? _error;
  int _renderTicket = 0;

  int get _effectivePageNumber {
    final raw = _manualPageOverride ?? widget.syncedPageNumber;
    if (_pageCount > 0) return raw.clamp(1, _pageCount);
    return raw < 1 ? 1 : raw;
  }

  @override
  void initState() {
    super.initState();
    unawaited(_loadPageCountAndRender());
  }

  @override
  void didUpdateWidget(covariant PdfDebugPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pdfPath != widget.pdfPath) {
      _manualPageOverride = null;
      _pageCount = 0;
      unawaited(_loadPageCountAndRender());
    } else if (oldWidget.syncedPageNumber != widget.syncedPageNumber) {
      // Auto-sync back to the newly active batch's PDF page.
      _manualPageOverride = null;
      unawaited(_renderCurrentPage());
    }
  }

  Future<void> _loadPageCountAndRender() async {
    try {
      final count = await widget.renderer.getPageCount(widget.pdfPath);
      if (mounted) {
        setState(() => _pageCount = count);
      }
    } catch (_) {
      // Page count is optional; rendering still attempts the target page.
    }
    await _renderCurrentPage();
  }

  Future<void> _renderCurrentPage() async {
    final ticket = ++_renderTicket;
    final pageIdx = _effectivePageNumber - 1;
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final results = await Future.wait<Object?>([
        widget.renderer.renderPage(
          widget.pdfPath,
          pageIndex: pageIdx,
          width: widget.isFullPdfMode ? 1200 : 900,
        ),
        widget.wordLayoutExtractor.extractPageWords(
          widget.pdfPath,
          pageIndex: pageIdx,
        ),
      ]);
      if (!mounted || ticket != _renderTicket) return;
      final bytes = results[0] as Uint8List?;
      final layout = results[1] as PdfPageWordLayout?;
      setState(() {
        _pageBytes = bytes;
        _wordLayout = layout;
        _loading = false;
        if (bytes == null) {
          _error = 'No se pudo renderizar la página $_effectivePageNumber.';
        }
      });
    } catch (e) {
      if (!mounted || ticket != _renderTicket) return;
      setState(() {
        _loading = false;
        _error = 'Error PDF: $e';
      });
    }
  }

  void _nudgePage(int delta) {
    final next = _effectivePageNumber + delta;
    if (next < 1) return;
    if (_pageCount > 0 && next > _pageCount) return;
    setState(() => _manualPageOverride = next);
    unawaited(_renderCurrentPage());
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final page = _effectivePageNumber;
    final totalLabel = _pageCount > 0 ? '/$_pageCount' : '';

    final karaokeMatch = _manualPageOverride == null
        ? PdfKaraokeAligner.align(
            layout: _wordLayout,
            spokenWords: widget.spokenWords,
            activeWordIndex: widget.activeWordIndex,
          )
        : PdfKaraokeMatch.empty;

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          decoration: BoxDecoration(
            color: colorScheme.surfaceContainerLow,
            border: Border(
              bottom: BorderSide(
                color: colorScheme.outlineVariant.withAlpha(130),
              ),
            ),
          ),
          child: Row(
            children: [
              IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                tooltip: 'Página anterior',
                onPressed: page > 1 ? () => _nudgePage(-1) : null,
                icon: const Icon(Icons.chevron_left),
              ),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'PDF Pág. $page$totalLabel',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: colorScheme.primary,
                      ),
                    ),
                    Text(
                      'Lote ${widget.activeBatchIndex + 1}',
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (_manualPageOverride != null)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  iconSize: 16,
                  tooltip: 'Resincronizar con audio',
                  onPressed: () {
                    setState(() => _manualPageOverride = null);
                    unawaited(_renderCurrentPage());
                  },
                  icon: const Icon(Icons.sync),
                ),
              IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                tooltip: 'Página siguiente',
                onPressed: (_pageCount == 0 || page < _pageCount)
                    ? () => _nudgePage(1)
                    : null,
                icon: const Icon(Icons.chevron_right),
              ),
              if (widget.onToggleFullPdfMode != null)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  tooltip: widget.isFullPdfMode
                      ? 'Vista dividida (Texto + PDF)'
                      : 'Leer directo sobre PDF',
                  onPressed: widget.onToggleFullPdfMode,
                  icon: Icon(
                    widget.isFullPdfMode
                        ? Icons.close_fullscreen
                        : Icons.open_in_full,
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: Container(
            color: colorScheme.surfaceContainerLowest,
            child: _error != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(
                        _error!,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  )
                : _pageBytes == null
                ? const Center(
                    child: SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                : Stack(
                    children: [
                      InteractiveViewer(
                        minScale: 1.0,
                        maxScale: 4.0,
                        child: Center(
                          child: AspectRatio(
                            aspectRatio: _wordLayout?.aspectRatio ?? (8.5 / 11),
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                Image.memory(
                                  _pageBytes!,
                                  fit: BoxFit.fill,
                                  gaplessPlayback: true,
                                ),
                                if (karaokeMatch.sentenceBoxes.isNotEmpty ||
                                    karaokeMatch.activeWordBox != null)
                                  CustomPaint(
                                    key: const ValueKey('pdf_karaoke_overlay'),
                                    painter: _PdfKaraokeOverlayPainter(
                                      sentenceBoxes: karaokeMatch.sentenceBoxes,
                                      activeWordBox: karaokeMatch.activeWordBox,
                                      sentenceColor:
                                          const Color(0xFFFFD54F).withAlpha(65),
                                      activeWordColor:
                                          const Color(0xFFFFB300).withAlpha(140),
                                      underlineColor: const Color(0xFFE65100),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (_loading)
                        const Positioned(
                          top: 8,
                          right: 8,
                          child: SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        ),
                    ],
                  ),
          ),
        ),
      ],
    );
  }
}

class _PdfKaraokeOverlayPainter extends CustomPainter {
  const _PdfKaraokeOverlayPainter({
    required this.sentenceBoxes,
    required this.activeWordBox,
    required this.sentenceColor,
    required this.activeWordColor,
    required this.underlineColor,
  });

  final List<PdfWordBox> sentenceBoxes;
  final PdfWordBox? activeWordBox;
  final Color sentenceColor;
  final Color activeWordColor;
  final Color underlineColor;

  Rect _toRect(PdfWordBox box, Size size) {
    const padX = 1.5;
    const padY = 1.0;
    return Rect.fromLTWH(
      (box.normLeft * size.width - padX).clamp(0.0, size.width),
      (box.normTop * size.height - padY).clamp(0.0, size.height),
      (box.normWidth * size.width + padX * 2).clamp(2.0, size.width),
      (box.normHeight * size.height + padY * 2).clamp(2.0, size.height),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final sentencePaint = Paint()..color = sentenceColor;
    for (final box in sentenceBoxes) {
      final r = _toRect(box, size);
      canvas.drawRRect(
        RRect.fromRectAndRadius(r, const Radius.circular(3)),
        sentencePaint,
      );
    }

    final active = activeWordBox;
    if (active != null) {
      final r = _toRect(active, size);
      final activePaint = Paint()..color = activeWordColor;
      canvas.drawRRect(
        RRect.fromRectAndRadius(r, const Radius.circular(3)),
        activePaint,
      );
      final linePaint = Paint()
        ..color = underlineColor
        ..strokeWidth = 2.0;
      canvas.drawLine(
        Offset(r.left, r.bottom),
        Offset(r.right, r.bottom),
        linePaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _PdfKaraokeOverlayPainter oldDelegate) {
    return oldDelegate.activeWordBox != activeWordBox ||
        oldDelegate.sentenceBoxes.length != sentenceBoxes.length;
  }
}
