import 'dart:collection';
import 'package:flutter/services.dart';

/// Platform-agnostic interface for rendering individual source PDF pages to PNG
/// bytes for the side-by-side Debug PDF Split View.
abstract class PdfPageRenderer {
  Future<int> getPageCount(String pdfPath);

  /// Renders the 0-based [pageIndex] of [pdfPath] to PNG bytes.
  Future<Uint8List?> renderPage(
    String pdfPath, {
    required int pageIndex,
    int width = 900,
  });
}

/// Android native `android.graphics.pdf.PdfRenderer` backed implementation via
/// `MethodChannel`, with an in-memory LRU cache so adjacent page jumps are instant.
class NativePdfPageRenderer implements PdfPageRenderer {
  NativePdfPageRenderer({this.maxCachedPages = 8});

  static const _channel = MethodChannel('com.miaortizma.reader/pdf_renderer');

  final int maxCachedPages;
  final LinkedHashMap<String, Uint8List> _cache = LinkedHashMap();
  final Map<String, int> _pageCountCache = {};

  @override
  Future<int> getPageCount(String pdfPath) async {
    final cached = _pageCountCache[pdfPath];
    if (cached != null) return cached;
    final count =
        await _channel.invokeMethod<int>('getPageCount', {'path': pdfPath}) ??
        0;
    if (count > 0) {
      _pageCountCache[pdfPath] = count;
    }
    return count;
  }

  @override
  Future<Uint8List?> renderPage(
    String pdfPath, {
    required int pageIndex,
    int width = 900,
  }) async {
    final key = '$pdfPath#$pageIndex@$width';
    final existing = _cache.remove(key);
    if (existing != null) {
      _cache[key] = existing;
      return existing;
    }

    final bytes = await _channel.invokeMethod<Uint8List>('renderPage', {
      'path': pdfPath,
      'pageIndex': pageIndex,
      'width': width,
    });
    if (bytes != null) {
      _cache[key] = bytes;
      while (_cache.length > maxCachedPages) {
        _cache.remove(_cache.keys.first);
      }
    }
    return bytes;
  }
}
