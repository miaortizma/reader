"""PDF extraction, TTS text cleaning, scanned-PDF detection, and batch chunking.

Runs inside a Google Colab runtime (via `execute_code`) and writes `manifest.json`
under the job directory, emitting a sentinel-wrapped JSON summary to stdout.
"""

from __future__ import annotations

import json
import os
import re
from collections import Counter
from dataclasses import asdict, dataclass
from typing import Any, Sequence

MARKER_START = "<<<READER_JSON_START>>>"
MARKER_END = "<<<READER_JSON_END>>>"

_SENTENCE_SPLIT_RE = re.compile(r"(?<=[.!?…])\s+(?=[A-ZÁÉÍÓÚÜÑ0-9\"'«¿¡(])")
_HYPHEN_BREAK_RE = re.compile(r"([A-Za-zÁÉÍÓÚáéíóúÜüÑñ])-\s*\n\s*([A-Za-zÁÉÍÓÚáéíóúÜüÑñ])")
_URL_RE = re.compile(r"https?://\S+|www\.\S+", re.IGNORECASE)
_CITATION_RE = re.compile(r"\[\s*\d+(?:\s*[-,]\s*\d+)*\s*\]")
_PAGE_NUMBER_RE = re.compile(r"^\s*(?:p(?:ág\.?|age)?\s*)?\d{1,4}\s*$", re.IGNORECASE)


@dataclass
class TextChunk:
    chunk_index: int
    chapter_index: int
    text: str
    char_count: int


@dataclass
class ChapterInfo:
    chapter_index: int
    title: str
    start_page: int
    end_page: int
    chunk_count: int


@dataclass
class BatchInfo:
    batch_index: int
    chapter_index: int
    chapter_title: str
    chunks: list[dict[str, Any]]


def emit_marked_json(payload: dict[str, Any]) -> None:
    """Prints JSON wrapped with Reader sentinel markers so Dart ignores noisy logs."""
    print(f"\n{MARKER_START}\n{json.dumps(payload, ensure_ascii=False)}\n{MARKER_END}\n", flush=True)


def strip_repeated_headers_footers(pages: Sequence[str], threshold: float = 0.4) -> list[str]:
    """Removes running headers, footers, and standalone page numbers repeated across pages."""
    if len(pages) < 3:
        cleaned_short: list[str] = []
        for page in pages:
            lines = [ln for ln in page.splitlines() if not _PAGE_NUMBER_RE.match(ln)]
            cleaned_short.append("\n".join(lines))
        return cleaned_short

    first_lines: Counter[str] = Counter()
    last_lines: Counter[str] = Counter()
    split_pages: list[list[str]] = []

    for page in pages:
        lines = [ln.strip() for ln in page.splitlines() if ln.strip()]
        split_pages.append(lines)
        if lines:
            first_lines[lines[0]] += 1
            last_lines[lines[-1]] += 1

    min_count = max(2, int(len(pages) * threshold))
    headers = {ln for ln, count in first_lines.items() if count >= min_count and len(ln) <= 120}
    footers = {ln for ln, count in last_lines.items() if count >= min_count and len(ln) <= 120}

    cleaned_pages: list[str] = []
    for lines in split_pages:
        if lines and lines[0] in headers:
            lines = lines[1:]
        if lines and lines[-1] in footers:
            lines = lines[:-1]
        lines = [ln for ln in lines if not _PAGE_NUMBER_RE.match(ln)]
        cleaned_pages.append("\n".join(lines))
    return cleaned_pages


def clean_text_for_tts(text: str, strip_citations: bool = True) -> str:
    """Cleans raw extracted PDF text into natural spoken prose."""
    if not text:
        return ""
    cleaned = text.replace("\r\n", "\n").replace("\r", "\n")
    # Rejoin words broken across lines with a hyphen (e.g. "arquitec-\ntura" -> "arquitectura").
    cleaned = _HYPHEN_BREAK_RE.sub(r"\1\2", cleaned)
    # Preserve paragraph breaks while collapsing single line wraps.
    cleaned = re.sub(r"\n{2,}", "\n\n", cleaned)
    paragraphs = []
    for para in cleaned.split("\n\n"):
        joined = re.sub(r"\s*\n\s*", " ", para).strip()
        if not joined:
            continue
        joined = _URL_RE.sub("", joined)
        if strip_citations:
            joined = _CITATION_RE.sub("", joined)
        joined = re.sub(r"\s{2,}", " ", joined).strip()
        if joined:
            paragraphs.append(joined)
    return "\n\n".join(paragraphs)


def split_into_tts_chunks(
    text: str,
    max_chars: int = 380,
    min_chars: int = 120,
) -> list[str]:
    """Splits cleaned prose into sentence-aligned chunks suited for natural TTS synthesis."""
    if not text.strip():
        return []

    chunks: list[str] = []
    for paragraph in text.split("\n\n"):
        para = paragraph.strip()
        if not para:
            continue
        sentences = _SENTENCE_SPLIT_RE.split(para)
        current = ""
        for sentence in sentences:
            sentence = sentence.strip()
            if not sentence:
                continue
            # Hard-split overly long single sentences on commas/spaces.
            if len(sentence) > max_chars:
                if current:
                    chunks.append(current)
                    current = ""
                chunks.extend(_split_long_sentence(sentence, max_chars))
                continue

            if not current:
                current = sentence
            elif len(current) + 1 + len(sentence) <= max_chars:
                current = f"{current} {sentence}"
            else:
                chunks.append(current)
                current = sentence

        if current:
            if chunks and len(current) < min_chars and len(chunks[-1]) + 1 + len(current) <= max_chars + 60:
                chunks[-1] = f"{chunks[-1]} {current}"
            else:
                chunks.append(current)

    return chunks


def _split_long_sentence(sentence: str, max_chars: int) -> list[str]:
    parts: list[str] = []
    remaining = sentence.strip()
    while len(remaining) > max_chars:
        window = remaining[:max_chars]
        cut = max(window.rfind("; "), window.rfind(", "), window.rfind(" "))
        if cut < max_chars // 3:
            cut = max_chars
        parts.append(remaining[:cut].strip())
        remaining = remaining[cut:].strip()
    if remaining:
        parts.append(remaining)
    return parts


def detect_language_simple(sample_text: str) -> str:
    """Lightweight Spanish/English language detector requiring zero external packages."""
    lower = f" {sample_text.lower()} "
    es_markers = (" de ", " la ", " que ", " el ", " en ", " los ", " las ", " por ", " para ", " con ")
    en_markers = (" the ", " and ", " of ", " to ", " in ", " that ", " is ", " for ", " with ", " this ")
    es_score = sum(lower.count(tok) for tok in es_markers)
    en_score = sum(lower.count(tok) for tok in en_markers)
    return "es" if es_score >= en_score else "en"


def build_chapters_from_pages(
    cleaned_pages: Sequence[str],
    toc: Sequence[Sequence[Any]],
) -> list[tuple[str, int, int, str]]:
    """Groups pages into chapters using the PDF TOC when present, or a single/paged structure."""
    total_pages = len(cleaned_pages)
    if total_pages == 0:
        return []

    top_entries: list[tuple[str, int]] = []
    for entry in toc:
        if len(entry) >= 3:
            level, title, page_1based = entry[0], str(entry[1]).strip(), int(entry[2])
            if level == 1 and 1 <= page_1based <= total_pages and title:
                top_entries.append((title, page_1based - 1))

    # Deduplicate entries pointing to the same start page.
    deduped: list[tuple[str, int]] = []
    seen_starts: set[int] = set()
    for title, start_idx in sorted(top_entries, key=lambda x: x[1]):
        if start_idx not in seen_starts:
            seen_starts.add(start_idx)
            deduped.append((title, start_idx))

    if not deduped:
        # Group into virtual sections of 15 pages if the PDF has no TOC.
        section_size = 15
        chapters: list[tuple[str, int, int, str]] = []
        for start in range(0, total_pages, section_size):
            end = min(total_pages - 1, start + section_size - 1)
            label = (
                "Documento completo"
                if total_pages <= section_size
                else f"Sección {len(chapters) + 1} (págs. {start + 1}-{end + 1})"
            )
            text = "\n\n".join(cleaned_pages[start : end + 1])
            chapters.append((label, start + 1, end + 1, text))
        return chapters

    chapters = []
    if deduped[0][1] > 0:
        intro_end = deduped[0][1] - 1
        intro_text = "\n\n".join(cleaned_pages[0 : intro_end + 1])
        if intro_text.strip():
            chapters.append(("Introducción", 1, intro_end + 1, intro_text))

    for i, (title, start_idx) in enumerate(deduped):
        end_idx = deduped[i + 1][1] - 1 if i + 1 < len(deduped) else total_pages - 1
        if end_idx < start_idx:
            continue
        text = "\n\n".join(cleaned_pages[start_idx : end_idx + 1])
        if text.strip():
            chapters.append((title, start_idx + 1, end_idx + 1, text))
    return chapters


def prepare_pages_to_manifest(
    raw_pages: Sequence[str],
    toc: Sequence[Sequence[Any]],
    job_id: str,
    title: str,
    language_override: str = "auto",
    chunks_per_batch: int = 18,
    max_chunk_chars: int = 380,
) -> dict[str, Any]:
    """Converts extracted raw page strings into a structured chapter & batch manifest."""
    stripped_pages = strip_repeated_headers_footers(raw_pages)
    cleaned_pages = [clean_text_for_tts(p) for p in stripped_pages]

    total_chars = sum(len(p) for p in cleaned_pages)
    avg_chars = total_chars / max(1, len(cleaned_pages))
    if total_chars < 60 or (len(cleaned_pages) >= 3 and avg_chars < 25):
        return {
            "ok": False,
            "error_code": "SCANNED_PDF_DETECTED",
            "message": (
                "Este PDF parece ser escaneado o compuesto solo por imágenes "
                f"(promedio {avg_chars:.1f} caracteres/página). Se requiere OCR."
            ),
            "page_count": len(cleaned_pages),
            "total_chars": total_chars,
        }

    detected_lang = (
        language_override
        if language_override and language_override != "auto"
        else detect_language_simple("\n".join(cleaned_pages[:5]))
    )

    chapter_tuples = build_chapters_from_pages(cleaned_pages, toc)
    chapters_out: list[dict[str, Any]] = []
    batches_out: list[dict[str, Any]] = []

    global_chunk_idx = 0
    batch_idx = 0

    for chap_idx, (chap_title, start_p, end_p, chap_text) in enumerate(chapter_tuples):
        chunk_texts = split_into_tts_chunks(chap_text, max_chars=max_chunk_chars)
        if not chunk_texts:
            continue
        chapters_out.append(
            asdict(
                ChapterInfo(
                    chapter_index=chap_idx,
                    title=chap_title,
                    start_page=start_p,
                    end_page=end_p,
                    chunk_count=len(chunk_texts),
                )
            )
        )

        chap_chunks: list[dict[str, Any]] = []
        for text in chunk_texts:
            chap_chunks.append(
                asdict(
                    TextChunk(
                        chunk_index=global_chunk_idx,
                        chapter_index=chap_idx,
                        text=text,
                        char_count=len(text),
                    )
                )
            )
            global_chunk_idx += 1

        for i in range(0, len(chap_chunks), chunks_per_batch):
            slice_chunks = chap_chunks[i : i + chunks_per_batch]
            batches_out.append(
                asdict(
                    BatchInfo(
                        batch_index=batch_idx,
                        chapter_index=chap_idx,
                        chapter_title=chap_title,
                        chunks=slice_chunks,
                    )
                )
            )
            batch_idx += 1

    return {
        "ok": True,
        "job_id": job_id,
        "title": title,
        "language": detected_lang,
        "page_count": len(cleaned_pages),
        "total_chars": total_chars,
        "total_chunks": global_chunk_idx,
        "total_batches": len(batches_out),
        "chapters": chapters_out,
        "batches": batches_out,
    }


def prepare_pdf_job(
    pdf_path: str,
    output_dir: str,
    job_id: str,
    title: str = "",
    language: str = "auto",
    chunks_per_batch: int = 18,
    max_chunk_chars: int = 380,
) -> dict[str, Any]:
    """Opens a PDF with PyMuPDF (`fitz`), prepares batches, saves `manifest.json`, and returns summary."""
    import fitz  # PyMuPDF

    os.makedirs(output_dir, exist_ok=True)
    doc = fitz.open(pdf_path)
    try:
        raw_pages = [page.get_text("text", sort=True) for page in doc]
        toc = doc.get_toc() or []
        resolved_title = (
            title.strip()
            or (doc.metadata.get("title") or "").strip()
            or os.path.splitext(os.path.basename(pdf_path))[0]
        )
    finally:
        doc.close()

    manifest = prepare_pages_to_manifest(
        raw_pages=raw_pages,
        toc=toc,
        job_id=job_id,
        title=resolved_title,
        language_override=language,
        chunks_per_batch=chunks_per_batch,
        max_chunk_chars=max_chunk_chars,
    )

    manifest_path = os.path.join(output_dir, "manifest.json")
    with open(manifest_path, "w", encoding="utf-8") as f:
        json.dump(manifest, f, ensure_ascii=False, indent=2)

    if not manifest.get("ok"):
        emit_marked_json(manifest)
        return manifest

    # Emit compact summary (full chunk text remains in manifest.json on Colab disk).
    summary = {
        "ok": True,
        "job_id": manifest["job_id"],
        "title": manifest["title"],
        "language": manifest["language"],
        "page_count": manifest["page_count"],
        "total_chars": manifest["total_chars"],
        "total_chunks": manifest["total_chunks"],
        "total_batches": manifest["total_batches"],
        "chapters": manifest["chapters"],
        "batches": [
            {
                "batch_index": b["batch_index"],
                "chapter_index": b["chapter_index"],
                "chapter_title": b["chapter_title"],
                "chunk_count": len(b["chunks"]),
                "preview_text": b["chunks"][0]["text"][:140] if b["chunks"] else "",
            }
            for b in manifest["batches"]
        ],
    }
    emit_marked_json(summary)
    return summary
