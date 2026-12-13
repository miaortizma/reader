"""Unit tests for the Colab Python worker scripts (`pdf_prepare.py` and `tts_runner.py`)."""

from __future__ import annotations

import json
import os
import sys
import tempfile
import unittest

WORKER_DIR = os.path.abspath(
    os.path.join(os.path.dirname(__file__), "..", "app", "assets", "colab_worker")
)
if WORKER_DIR not in sys.path:
    sys.path.insert(0, WORKER_DIR)

import pdf_prepare  # noqa: E402
import tts_runner  # noqa: E402


class TestPdfPrepare(unittest.TestCase):
    def test_strip_headers_footers_and_page_numbers(self) -> None:
        pages = [
            "Libro de Prueba\nPrimer párrafo importante.\n1",
            "Libro de Prueba\nSegundo párrafo interesante.\n2",
            "Libro de Prueba\nTercer párrafo final.\n3",
        ]
        stripped = pdf_prepare.strip_repeated_headers_footers(pages)
        self.assertEqual(stripped[0], "Primer párrafo importante.")
        self.assertEqual(stripped[1], "Segundo párrafo interesante.")
        self.assertEqual(stripped[2], "Tercer párrafo final.")

    def test_clean_text_dehyphenates_and_removes_urls_and_citations(self) -> None:
        raw = (
            "La arquitec-\ntura moderna [1, 2] permite escalar sistemas.\n"
            "Visita https://example.com/docs para más detalles.\n\n"
            "Nuevo párrafo limpio."
        )
        cleaned = pdf_prepare.clean_text_for_tts(raw)
        self.assertIn("arquitectura moderna permite escalar sistemas.", cleaned)
        self.assertNotIn("https://example.com", cleaned)
        self.assertNotIn("[1, 2]", cleaned)
        self.assertIn("\n\nNuevo párrafo limpio.", cleaned)

    def test_detects_scanned_pdf_without_extractable_text(self) -> None:
        raw_pages = ["", "   ", "\n", "12"]
        manifest = pdf_prepare.prepare_pages_to_manifest(
            raw_pages=raw_pages,
            toc=[],
            job_id="job-scan",
            title="Escaneado",
        )
        self.assertFalse(manifest["ok"])
        self.assertEqual(manifest["error_code"], "SCANNED_PDF_DETECTED")

    def test_builds_toc_chapters_and_batches_in_spanish(self) -> None:
        pages = [
            "Capítulo uno explica la historia de la computación moderna y sus fundamentos teóricos en detalle.",
            "Además describe cómo los algoritmos transformaron la industria de la ingeniería de software.",
            "Capítulo dos profundiza en las redes neuronales para síntesis de voz natural en español.",
        ]
        toc = [
            [1, "Capítulo 1: Fundamentos", 1],
            [1, "Capítulo 2: Síntesis de Voz", 3],
        ]
        manifest = pdf_prepare.prepare_pages_to_manifest(
            raw_pages=pages,
            toc=toc,
            job_id="job-es",
            title="Guía de IA",
            chunks_per_batch=1,
        )
        self.assertTrue(manifest["ok"])
        self.assertEqual(manifest["language"], "es")
        self.assertEqual(len(manifest["chapters"]), 2)
        self.assertGreaterEqual(manifest["total_batches"], 2)


class TestTtsRunner(unittest.TestCase):
    def test_synthesize_batch_with_mock_engine(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            job_dir = os.path.join(tmpdir, "content", "reader", "jobs", "j1")
            os.makedirs(job_dir, exist_ok=True)
            manifest = {
                "ok": True,
                "job_id": "j1",
                "language": "es",
                "batches": [
                    {
                        "batch_index": 0,
                        "chapter_index": 0,
                        "chapter_title": "Capítulo 1",
                        "chunks": [
                            {"chunk_index": 0, "text": "Hola mundo desde Google Colab."},
                            {"chunk_index": 1, "text": "Segunda oración de prueba."},
                        ],
                    }
                ],
            }
            with open(os.path.join(job_dir, "manifest.json"), "w", encoding="utf-8") as f:
                json.dump(manifest, f)

            result = tts_runner.synthesize_batch(
                job_dir=job_dir,
                batch_index=0,
                engine_name="mock",
                language="es",
                remote_root=os.path.join(tmpdir, "content"),
            )

            self.assertTrue(result["ok"])
            self.assertEqual(result["batch_index"], 0)
            self.assertTrue(os.path.exists(result["local_path"]))
            self.assertGreater(os.path.getsize(result["local_path"]), 0)
            self.assertTrue(result["remote_path"].startswith("content/reader/jobs/j1/audio/"))
            self.assertEqual(len(result["chunk_timings"]), 2)
            self.assertGreater(result["duration_sec"], 0.2)


if __name__ == "__main__":
    unittest.main()
