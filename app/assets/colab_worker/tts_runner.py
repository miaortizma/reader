"""GPU TTS batch synthesizer running inside a persistent Google Colab Jupyter session.

Supports pluggable engines (Qwen3-TTS, Kokoro-82M, Chatterbox, and a lightweight mock
engine for automated unit tests) and encodes normalized Ogg Opus (`.ogg`) audio files
via FFmpeg for accurate ExoPlayer/just_audio seeking on Android.
"""

from __future__ import annotations

import abc
import json
import math
import os
import shutil
import struct
import subprocess
import wave
from typing import Any

MARKER_START = "<<<READER_JSON_START>>>"
MARKER_END = "<<<READER_JSON_END>>>"

# Persists loaded models in GPU VRAM across `execute_code` calls within the same Colab session.
_ENGINE_CACHE: dict[str, "TTSEngine"] = {}


def emit_marked_json(payload: dict[str, Any]) -> None:
    print(f"\n{MARKER_START}\n{json.dumps(payload, ensure_ascii=False)}\n{MARKER_END}\n", flush=True)


class TTSEngine(abc.ABC):
    """Abstract strategy interface for GPU TTS backends."""

    @property
    @abc.abstractmethod
    def sample_rate(self) -> int:
        ...

    @abc.abstractmethod
    def synthesize_chunk(
        self,
        text: str,
        language: str,
        voice: str,
    ) -> list[float]:
        """Returns mono float32 PCM samples normalized to [-1.0, 1.0]."""


def _to_float_list(audio: Any) -> list[float]:
    """Safely converts PyTorch tensors or NumPy arrays into a flat Python float list."""
    if audio is None:
        return []
    if hasattr(audio, "detach"):
        audio = audio.detach().cpu().float().numpy()
    if hasattr(audio, "reshape"):
        audio = audio.reshape(-1)
    if hasattr(audio, "astype"):
        return audio.astype("float32").tolist()
    return [float(x) for x in audio]


class Qwen3TTSEngine(TTSEngine):
    """Qwen3-TTS (Apache 2.0) — recommended for Spanish & multilingual audiobooks."""

    def __init__(self, model_id: str = "Qwen/Qwen3-TTS-12Hz-0.6B-CustomVoice") -> None:
        import torch
        from qwen_tts import Qwen3TTSModel

        if torch.cuda.is_available():
            device = "cuda:0"
            # Tesla T4 (SM 7.5) does not have native bfloat16; fall back to float16 on T4.
            dtype = torch.bfloat16 if torch.cuda.is_bf16_supported() else torch.float16
        else:
            device = "cpu"
            dtype = torch.float32

        self._model = Qwen3TTSModel.from_pretrained(
            model_id,
            device_map=device,
            dtype=dtype,
        )
        self._sample_rate = 24000

    @property
    def sample_rate(self) -> int:
        return self._sample_rate

    def synthesize_chunk(self, text: str, language: str, voice: str) -> list[float]:
        import torch

        lang_map = {"es": "Spanish", "en": "English", "fr": "French", "de": "German", "pt": "Portuguese"}
        resolved_lang = lang_map.get(language.lower(), "Spanish")
        speaker = voice or "Serena"
        with torch.inference_mode():
            wavs, sr = self._model.generate_custom_voice(
                text=text,
                language=resolved_lang,
                speaker=speaker,
            )
        self._sample_rate = int(sr)
        return _to_float_list(wavs[0])


class KokoroEngine(TTSEngine):
    """Kokoro-82M via `kokoro-onnx` (MIT/Apache 2.0) — native Python 3.13 support, ultra-fast."""

    _BASE_URL = "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0"
    _MODEL_FILE = "kokoro-v1.0.onnx"
    _VOICES_FILE = "voices-v1.0.bin"

    def __init__(self, cache_dir: str = "/content/reader/models/kokoro") -> None:
        import urllib.request
        from kokoro_onnx import Kokoro

        os.makedirs(cache_dir, exist_ok=True)
        model_path = os.path.join(cache_dir, self._MODEL_FILE)
        voices_path = os.path.join(cache_dir, self._VOICES_FILE)
        for fname, dest in ((self._MODEL_FILE, model_path), (self._VOICES_FILE, voices_path)):
            if not os.path.exists(dest) or os.path.getsize(dest) == 0:
                tmp = f"{dest}.part"
                urllib.request.urlretrieve(f"{self._BASE_URL}/{fname}", tmp)
                os.replace(tmp, dest)

        self._kokoro = Kokoro(model_path, voices_path)
        self._sample_rate = 24000

    @property
    def sample_rate(self) -> int:
        return self._sample_rate

    def synthesize_chunk(self, text: str, language: str, voice: str) -> list[float]:
        lang_map = {
            "es": "es",
            "en": "en-us",
            "fr": "fr-fr",
            "de": "de-de",
            "pt": "pt-br",
            "it": "it-it",
        }
        code = language.lower()[:2]
        resolved_lang = lang_map.get(code, "en-us")
        default_voice = "ef_dora" if code == "es" else "af_heart"
        resolved_voice = voice or default_voice
        samples, sr = self._kokoro.create(
            text,
            voice=resolved_voice,
            speed=1.0,
            lang=resolved_lang,
        )
        self._sample_rate = int(sr)
        return _to_float_list(samples)


class ChatterboxEngine(TTSEngine):
    """Chatterbox Multilingual (MIT) — expressive 23-language TTS."""

    def __init__(self) -> None:
        import torch
        from chatterbox.mtl_tts import ChatterboxMultilingualTTS

        device = "cuda" if torch.cuda.is_available() else "cpu"
        self._model = ChatterboxMultilingualTTS.from_pretrained(device=device)

    @property
    def sample_rate(self) -> int:
        return int(self._model.sr)

    def synthesize_chunk(self, text: str, language: str, voice: str) -> list[float]:
        import torch

        with torch.inference_mode():
            wav = self._model.generate(text, language_id=language.lower()[:2])
        return wav.squeeze().detach().cpu().numpy().astype("float32").tolist()


class MockSineEngine(TTSEngine):
    """Deterministic zero-dependency TTS engine used strictly for automated tests."""

    def __init__(self, sample_rate: int = 16000) -> None:
        self._sample_rate = sample_rate

    @property
    def sample_rate(self) -> int:
        return self._sample_rate

    def synthesize_chunk(self, text: str, language: str, voice: str) -> list[float]:
        duration_sec = max(0.12, min(0.5, len(text) / 500.0))
        total_samples = int(self._sample_rate * duration_sec)
        freq = 330.0 if language.startswith("es") else 440.0
        return [
            0.2 * math.sin(2.0 * math.pi * freq * (i / self._sample_rate))
            for i in range(total_samples)
        ]


def get_or_load_engine(engine_name: str, language: str = "es") -> TTSEngine:
    key = engine_name.lower().strip()
    if key in _ENGINE_CACHE:
        return _ENGINE_CACHE[key]

    if key in ("qwen3", "qwen3-tts", "qwen3_0.6b"):
        engine: TTSEngine = Qwen3TTSEngine("Qwen/Qwen3-TTS-12Hz-0.6B-CustomVoice")
    elif key in ("qwen3_1.7b", "qwen3-tts-1.7b"):
        engine = Qwen3TTSEngine("Qwen/Qwen3-TTS-12Hz-1.7B-CustomVoice")
    elif key in ("kokoro", "kokoro-82m", "kokoro-onnx"):
        engine = KokoroEngine()
    elif key == "chatterbox":
        engine = ChatterboxEngine()
    elif key == "mock":
        engine = MockSineEngine()
    else:
        raise ValueError(f"Motor TTS no soportado: {engine_name}")

    _ENGINE_CACHE[key] = engine
    return engine


def write_pcm_wav(samples: list[float], sample_rate: int, wav_path: str) -> None:
    """Writes normalized float [-1, 1] mono samples to 16-bit PCM WAV (NumPy fast path + stdlib fallback)."""
    with wave.open(wav_path, "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(sample_rate)
        try:
            import numpy as np

            arr = np.asarray(samples, dtype=np.float32)
            np.clip(arr, -1.0, 1.0, out=arr)
            pcm16 = (arr * 32767.0).astype("<i2")
            wf.writeframes(pcm16.tobytes())
        except ImportError:
            packed = bytearray(len(samples) * 2)
            for idx, sample in enumerate(samples):
                clamped = max(-1.0, min(1.0, float(sample)))
                struct.pack_into("<h", packed, idx * 2, int(clamped * 32767.0))
            wf.writeframes(bytes(packed))


def encode_to_ogg_opus(wav_path: str, ogg_path: str, bitrate: str = "48k") -> str:
    """Normalizes loudness (-16 LUFS) and encodes WAV to Ogg Opus for Android ExoPlayer."""
    ffmpeg_bin = shutil.which("ffmpeg")
    if not ffmpeg_bin:
        # Fallback for minimal test environments without ffmpeg installed.
        shutil.copyfile(wav_path, ogg_path)
        return "wav_fallback"

    cmd = [
        ffmpeg_bin,
        "-y",
        "-i",
        wav_path,
        "-af",
        "loudnorm=I=-16:TP=-1.5:LRA=11",
        "-c:a",
        "libopus",
        "-b:a",
        bitrate,
        "-ac",
        "1",
        "-vbr",
        "on",
        "-application",
        "voip",
        ogg_path,
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode != 0:
        raise RuntimeError(f"FFmpeg encoding failed: {proc.stderr[-400:]}")
    return "ogg_opus"


def synthesize_batch(
    job_dir: str,
    batch_index: int,
    engine_name: str = "qwen3",
    voice: str = "",
    language: str = "es",
    pause_ms: int = 350,
    remote_root: str = "/content",
) -> dict[str, Any]:
    """Synthesizes one batch from `manifest.json`, writes `batch_XXXX.ogg`, and emits JSON."""
    manifest_path = os.path.join(job_dir, "manifest.json")
    with open(manifest_path, "r", encoding="utf-8") as f:
        manifest = json.load(f)

    batches = manifest.get("batches", [])
    matching = [b for b in batches if int(b["batch_index"]) == int(batch_index)]
    if not matching:
        raise ValueError(f"Batch {batch_index} no encontrado en {manifest_path}")
    batch = matching[0]

    resolved_lang = language or manifest.get("language", "es")
    engine = get_or_load_engine(engine_name, language=resolved_lang)
    sr = engine.sample_rate
    pause_samples = [0.0] * int(sr * (pause_ms / 1000.0))

    combined: list[float] = []
    timings: list[dict[str, Any]] = []
    cursor_sec = 0.0

    total_chunks = len(batch["chunks"])
    for idx, chunk in enumerate(batch["chunks"]):
        text = chunk["text"].strip()
        if not text:
            continue
        wav_samples = engine.synthesize_chunk(text, resolved_lang, voice)
        duration = len(wav_samples) / float(sr)
        print(
            f"[batch {batch_index}] chunk {idx + 1}/{total_chunks} ({duration:.1f}s)",
            flush=True,
        )
        timings.append(
            {
                "chunk_index": chunk["chunk_index"],
                "start_sec": round(cursor_sec, 3),
                "end_sec": round(cursor_sec + duration, 3),
                "text": text,
            }
        )
        combined.extend(wav_samples)
        cursor_sec += duration
        if idx < total_chunks - 1:
            combined.extend(pause_samples)
            cursor_sec += pause_ms / 1000.0

    # Release cached PyTorch GPU blocks between batches to prevent VRAM fragmentation.
    try:
        import torch

        if torch.cuda.is_available():
            torch.cuda.empty_cache()
    except ImportError:
        pass

    audio_dir = os.path.join(job_dir, "audio")
    os.makedirs(audio_dir, exist_ok=True)
    wav_path = os.path.join(audio_dir, f"batch_{batch_index:04d}.wav")
    ogg_path = os.path.join(audio_dir, f"batch_{batch_index:04d}.ogg")

    write_pcm_wav(combined, sr, wav_path)
    codec = encode_to_ogg_opus(wav_path, ogg_path)
    if os.path.exists(wav_path):
        os.remove(wav_path)

    # Colab ConnectionInfo expects absolute path without leading slash (e.g. `content/reader/...`).
    rel_from_root = os.path.relpath(ogg_path, os.path.dirname(remote_root))
    remote_path = rel_from_root.replace("\\", "/").lstrip("/")

    result = {
        "ok": True,
        "batch_index": batch_index,
        "chapter_index": batch["chapter_index"],
        "chapter_title": batch["chapter_title"],
        "local_path": ogg_path,
        "remote_path": remote_path,
        "codec": codec,
        "duration_sec": round(cursor_sec, 3),
        "chunk_timings": timings,
    }
    emit_marked_json(result)
    return result
