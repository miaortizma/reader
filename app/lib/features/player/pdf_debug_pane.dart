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
    this.onTapPdfPage,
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

  /// Invoked when the user taps on the rendered PDF page. Provides the 1-based
  /// [pageNumber] and a short window of surrounding words near the tap point
  /// (empty if the page had no extractable text near the tap).
  final void Function(int pageNumber, List<String> contextWords)? onTapPdfPage;

  @override
  State<PdfDebugPane> createState() => _PdfDebugPaneState();
}

class _PdfDebugPaneState extends State<PdfDebugPane> {
  final ScrollController _fitWidthScrollController = ScrollController();
  Uint8List? _pageBytes;
  PdfPageWordLayout? _wordLayout;
  int _pageCount = 0;
  int? _manualPageOverride;
  int? _spilloverPageNumber;
  bool? _fitWidthOverride;
  bool _loading = true;
  String? _error;
  int _renderTicket = 0;
  double? _lastAutoScrolledNormTop;
  Orientation? _lastOrientation;

  @override
  void dispose() {
    _fitWidthScrollController.dispose();
    super.dispose();
  }

  int get _effectivePageNumber {
    final raw =
        _manualPageOverride ?? _spilloverPageNumber ?? widget.syncedPageNumber;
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
      _spilloverPageNumber = null;
      _pageCount = 0;
      unawaited(_loadPageCountAndRender());
    } else if (oldWidget.syncedPageNumber != widget.syncedPageNumber) {
      // Auto-sync back to the newly active batch's PDF page.
      _manualPageOverride = null;
      _spilloverPageNumber = null;
      unawaited(_renderCurrentPage());
    } else if (oldWidget.activeBatchIndex != widget.activeBatchIndex) {
      // Playback moved to another batch; drop any stale manual or spillover page.
      final hadOverride =
          _manualPageOverride != null || _spilloverPageNumber != null;
      _manualPageOverride = null;
      _spilloverPageNumber = null;
      if (hadOverride) {
        unawaited(_renderCurrentPage());
      }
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
        _wordLayout = null;
        _error = null;
      });
    }
    try {
      final isLandscape =
          mounted && MediaQuery.orientationOf(context) == Orientation.landscape;
      final renderWidth = (widget.isFullPdfMode || isLandscape) ? 1400 : 960;
      final results = await Future.wait<Object?>([
        widget.renderer.renderPage(
          widget.pdfPath,
          pageIndex: pageIdx,
          width: renderWidth,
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
        _lastAutoScrolledNormTop = null;
        _loading = false;
        if (bytes == null) {
          _error = 'No se pudo renderizar la página $_effectivePageNumber.';
        }
      });
      if (_fitWidthScrollController.hasClients) {
        _fitWidthScrollController.jumpTo(0);
      }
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

  void _handlePageTap(Offset localPos, Size renderSize) {
    final callback = widget.onTapPdfPage;
    if (callback == null || renderSize.width <= 0 || renderSize.height <= 0) {
      return;
    }
    final normX = (localPos.dx / renderSize.width).clamp(0.0, 1.0);
    final normY = (localPos.dy / renderSize.height).clamp(0.0, 1.0);
    final words = _wordLayout?.words ?? const <PdfWordBox>[];
    if (words.isEmpty) {
      callback(_effectivePageNumber, const []);
      return;
    }

    var bestIdx = -1;
    var bestScore = double.infinity;
    for (var i = 0; i < words.length; i++) {
      final w = words[i];
      final insideX =
          normX >= w.normLeft - 0.01 &&
          normX <= w.normLeft + w.normWidth + 0.01;
      final insideY =
          normY >= w.normTop - 0.012 &&
          normY <= w.normTop + w.normHeight + 0.012;
      if (insideX && insideY) {
        bestIdx = i;
        bestScore = 0.0;
        break;
      }
      final cx = w.normLeft + w.normWidth / 2;
      final cy = w.normTop + w.normHeight / 2;
      // Weight vertical distance higher so tapping a line prefers words on that
      // exact line rather than lines above/below.
      final dy = (cy - normY).abs() * 3.0;
      final dx = (cx - normX).abs();
      final dist = dx + dy;
      if (dist < bestScore) {
        bestScore = dist;
        bestIdx = i;
      }
    }

    if (bestIdx < 0) {
      callback(_effectivePageNumber, const []);
      return;
    }

    final start = (bestIdx - 2).clamp(0, words.length - 1);
    final end = (bestIdx + 5).clamp(start + 1, words.length);
    final contextWords = [
      for (var i = start; i < end; i++) words[i].text,
    ];
    // Clear manual override since tapping the page will jump audio here.
    if (_manualPageOverride != null) {
      setState(() => _manualPageOverride = null);
    }
    callback(_effectivePageNumber, contextWords);
  }

  void _autoScrollFitWidthToHighlight(
    double normTop,
    double pagePixelHeight,
    double viewportHeight,
  ) {
    if (!_fitWidthScrollController.hasClients ||
        pagePixelHeight <= viewportHeight) {
      return;
    }
    if (_lastAutoScrolledNormTop != null &&
        (normTop - _lastAutoScrolledNormTop!).abs() < 0.04) {
      return;
    }
    _lastAutoScrolledNormTop = normTop;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_fitWidthScrollController.hasClients) return;
      final pos = _fitWidthScrollController.position;
      final target = (normTop * pagePixelHeight - viewportHeight * 0.32).clamp(
        pos.minScrollExtent,
        pos.maxScrollExtent,
      );
      if ((target - pos.pixels).abs() < 12.0) return;
      unawaited(
        _fitWidthScrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final orientation = MediaQuery.orientationOf(context);
    final isLandscape = orientation == Orientation.landscape;
    if (_lastOrientation != null && _lastOrientation != orientation) {
      // Reset manual fit override on rotation so landscape automatically
      // adopts readable Fit-Width and portrait adopts Fit-Page.
      _fitWidthOverride = null;
      _lastAutoScrolledNormTop = null;
    }
    _lastOrientation = orientation;
    final fitWidth = _fitWidthOverride ?? isLandscape;
    final page = _effectivePageNumber;
    final totalLabel = _pageCount > 0 ? '/$_pageCount' : '';

    final karaokeMatch = _manualPageOverride == null
        ? PdfKaraokeAligner.align(
            layout: _wordLayout,
            spokenWords: widget.spokenWords,
            activeWordIndex: widget.activeWordIndex,
          )
        : PdfKaraokeMatch.empty;

    // Auto-flip mid-batch when a cross-page fragment spills from Page N -> N+1
    // (or flip back to Page N if the user rewinds into the first half!).
    if (_manualPageOverride == null && !_loading && _wordLayout != null) {
      final canFlipNext = _pageCount <= 0 || page < _pageCount;
      if (karaokeMatch.isActiveWordPastPageEnd && canFlipNext) {
        final nextPage = page + 1;
        if (_spilloverPageNumber != nextPage) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || _manualPageOverride != null) return;
            if (_spilloverPageNumber == nextPage) return;
            setState(() => _spilloverPageNumber = nextPage);
            unawaited(_renderCurrentPage());
          });
        }
      } else if (_spilloverPageNumber != null &&
          karaokeMatch.isActiveWordBeforePageStart &&
          _spilloverPageNumber! > widget.syncedPageNumber) {
        final prevPage = _spilloverPageNumber! - 1;
        final nextSpill = prevPage <= widget.syncedPageNumber ? null : prevPage;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _manualPageOverride != null) return;
          if (_spilloverPageNumber == nextSpill) return;
          setState(() => _spilloverPageNumber = nextSpill);
          unawaited(_renderCurrentPage());
        });
      }
    }

    return Column(
      children: [
        Container(
          padding: EdgeInsets.symmetric(
            horizontal: 6,
            vertical: isLandscape ? 1 : 4,
          ),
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
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(width: 28, height: 32),
                iconSize: 18,
                tooltip: 'Página anterior',
                onPressed: page > 1 ? () => _nudgePage(-1) : null,
                icon: const Icon(Icons.chevron_left),
              ),
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    isLandscape
                        ? 'PDF Pág. $page$totalLabel · Lote ${widget.activeBatchIndex + 1}'
                        : 'PDF Pág. $page$totalLabel',
                    maxLines: 1,
                    softWrap: false,
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: colorScheme.primary,
                    ),
                  ),
                ),
              ),
              if (_manualPageOverride != null)
                IconButton(
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(width: 26, height: 32),
                  iconSize: 16,
                  tooltip: 'Resincronizar con audio',
                  onPressed: () {
                    setState(() => _manualPageOverride = null);
                    unawaited(_renderCurrentPage());
                  },
                  icon: const Icon(Icons.sync),
                ),
              IconButton(
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(width: 28, height: 32),
                iconSize: 18,
                tooltip: 'Página siguiente',
                onPressed: (_pageCount == 0 || page < _pageCount)
                    ? () => _nudgePage(1)
                    : null,
                icon: const Icon(Icons.chevron_right),
              ),
              IconButton(
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(width: 28, height: 32),
                iconSize: 17,
                tooltip: fitWidth
                    ? 'Ver página completa'
                    : 'Ajustar al ancho (leer cómodo)',
                onPressed: () => setState(() {
                  _fitWidthOverride = !fitWidth;
                  _lastAutoScrolledNormTop = null;
                }),
                icon: Icon(
                  fitWidth ? Icons.fit_screen_outlined : Icons.width_full,
                ),
              ),
              if (widget.onToggleFullPdfMode != null)
                IconButton(
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(width: 28, height: 32),
                  iconSize: 17,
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
                      LayoutBuilder(
                        builder: (context, viewportConstraints) {
                          final aspect = _wordLayout?.aspectRatio ?? (8.5 / 11);
                          Widget buildPdfPageSurface(double width, double height) {
                            final renderSize = Size(width, height);
                            return SizedBox(
                              width: width,
                              height: height,
                              child: GestureDetector(
                                key: const ValueKey('pdf_tap_surface'),
                                behavior: HitTestBehavior.opaque,
                                onTapUp: (details) => _handlePageTap(
                                  details.localPosition,
                                  renderSize,
                                ),
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    Image.memory(
                                      _pageBytes!,
                                      fit: BoxFit.fill,
                                      gaplessPlayback: true,
                                    ),
                                    if (karaokeMatch
                                            .sentenceBoxes.isNotEmpty ||
                                        karaokeMatch.activeWordBox != null)
                                      CustomPaint(
                                        key: const ValueKey(
                                          'pdf_karaoke_overlay',
                                        ),
                                        painter: _PdfKaraokeOverlayPainter(
                                          sentenceBoxes:
                                              karaokeMatch.sentenceBoxes,
                                          activeWordBox:
                                              karaokeMatch.activeWordBox,
                                          sentenceColor: const Color(
                                            0xFFFFD54F,
                                          ).withAlpha(65),
                                          activeWordColor: const Color(
                                            0xFFFFB300,
                                          ).withAlpha(140),
                                          underlineColor: const Color(
                                            0xFFE65100,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            );
                          }

                          if (fitWidth) {
                            final pageWidth = viewportConstraints.maxWidth;
                            final pageHeight = pageWidth / aspect;
                            final focusBox =
                                karaokeMatch.activeWordBox ??
                                (karaokeMatch.sentenceBoxes.isNotEmpty
                                    ? karaokeMatch.sentenceBoxes.first
                                    : null);
                            if (focusBox != null) {
                              _autoScrollFitWidthToHighlight(
                                focusBox.normTop,
                                pageHeight,
                                viewportConstraints.maxHeight,
                              );
                            }
                            return InteractiveViewer(
                              minScale: 1.0,
                              maxScale: 3.5,
                              child: SingleChildScrollView(
                                key: const ValueKey('pdf_fit_width_scroll'),
                                controller: _fitWidthScrollController,
                                child: buildPdfPageSurface(
                                  pageWidth,
                                  pageHeight,
                                ),
                              ),
                            );
                          }

                          return InteractiveViewer(
                            minScale: 1.0,
                            maxScale: 4.0,
                            child: Center(
                              child: AspectRatio(
                                aspectRatio: aspect,
                                child: LayoutBuilder(
                                  builder: (context, boxConstraints) =>
                                      buildPdfPageSurface(
                                        boxConstraints.maxWidth,
                                        boxConstraints.maxHeight,
                                      ),
                                ),
                              ),
                            ),
                          );
                        },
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
    if (oldDelegate.activeWordBox != activeWordBox) return true;
    if (oldDelegate.sentenceBoxes.length != sentenceBoxes.length) return true;
    for (var i = 0; i < sentenceBoxes.length; i++) {
      if (oldDelegate.sentenceBoxes[i] != sentenceBoxes[i]) return true;
    }
    return false;
  }
}
