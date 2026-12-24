# Reader — Offline PDF Audiobook Reader

**Offline-first Flutter Android app** that converts PDFs into synchronized karaoke audiobooks directly on your phone — zero backend, zero login, 100% private.

## Core Features (`v0.5.0`)
- **On-Device Offline TTS (`sherpa_onnx` + Kokoro-82M INT8):** Sentence-level streaming in a persistent warm `Isolate` with custom Spanish & English phonemizers and PDF kerning/contraction healing.
- **Interactive Navigation & Karaoke:** Automatic PDF bookmark/heading TOC parser, bidirectional infinite-scroll karaoke with `RenderBox` viewport alignment, weighted word highlighting, Portrait Focus Mode, and full-height Landscape side-rail layout.
- **Unified Bookmarks & Reading Progress:** Single `bookmarks` SQLite table (`auto_furthest` + `manual`), chapter + total book `%` on Library cards and the non-fullscreen reader bar, `Marcadores` tab, smart 2s resume rewind, and `Estadísticas técnicas` (Stats for nerds).
- **Persistent App-Wide Themes:** Light, Sepia, Dark, and AMOLED persisted in SQLite alongside font size (`16–28 pt`) and Serif/Sans-serif toggle.
- **Optional Google Colab GPU Backend:** Available in Settings for cloud GPU synthesis (`app/assets/colab_worker/`).

## Local Quality Gate & Visual Previews
```powershell
# Static analysis (strict) + unit, widget, integration & architecture guardrail tests
powershell -ExecutionPolicy Bypass -File scripts/verify.ps1

# Render Light, Sepia, Dark & AMOLED PNG previews in ~4s (outputs to build/theme_previews/)
powershell -ExecutionPolicy Bypass -File scripts/render_theme_previews.ps1

# Python worker unit tests
python -m unittest discover -s tests -v
```

## Documentation & Engineering Standards
- Agent onboarding & repo guardrails: [`AGENTS.md`](AGENTS.md)
- Live release status & backlog: [`docs/STATUS.md`](docs/STATUS.md)
- Architecture Decision Records: [`docs/adr/`](docs/adr/)
- Feature specifications (Spec-Driven Development): [`docs/specs/`](docs/specs/)
- Product benchmarks & roadmap: [`docs/product/`](docs/product/)
