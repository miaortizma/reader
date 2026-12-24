import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../core/pdf/native_pdf_page_renderer.dart';

/// Side-by-side debug viewer that renders the exact source PDF page image
/// synced to the currently active karaoke batch, with pinch-to-zoom and manual
/// page nudge controls for auditing PDF text extraction accuracy.
class PdfDebugPane extends StatefulWidget {
  const PdfDebugPane({
    super.key,
    required this.pdfPath,
    required this.syncedPageNumber,
    required this.activeBatchIndex,
    required this.renderer,
  });

  final String pdfPath;
  final int syncedPageNumber; // 1-based
  final int activeBatchIndex;
  final PdfPageRenderer renderer;

  @override
  State<PdfDebugPane> createState() => _PdfDebugPaneState();
}

class _PdfDebugPaneState extends State<PdfDebugPane> {
  Uint8List? _pageBytes;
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
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final bytes = await widget.renderer.renderPage(
        widget.pdfPath,
        pageIndex: _effectivePageNumber - 1,
        width: 900,
      );
      if (!mounted || ticket != _renderTicket) return;
      setState(() {
        _pageBytes = bytes;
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

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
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
                          child: Image.memory(
                            _pageBytes!,
                            fit: BoxFit.contain,
                            gaplessPlayback: true,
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
