"""Pluggable local ASR engine manager with single-active-model memory discipline."""

from __future__ import annotations

import importlib.util
import re
import threading
import time
from dataclasses import dataclass
from pathlib import Path

from alwaysdive_asr.audio import DecodedAudio
from alwaysdive_asr.models import MODEL_CATALOG, ensure_model, resolve_cache_dir

_SENSEVOICE_TAG_RE = re.compile(r"<\|([^|]+)\|>")
_LANG_CODES = {"zh", "en", "yue", "ja", "ko", "nospeech"}

# Qwen3-ASR in mlx-audio accepts natural language names or None for auto-detection.
_QWEN3_LANGUAGE_MAP = {
    "zh": "Chinese",
    "zh-cn": "Chinese",
    "zh-hans": "Chinese",
    "en": "English",
    "ja": "Japanese",
    "ko": "Korean",
    "yue": "Cantonese",
}


@dataclass(frozen=True)
class TranscriptionOutput:
    text: str
    language: str | None
    audio_tags: list[str]
    model: str
    latency_ms: float
    duration_seconds: float


def _normalize_language(raw_lang: object) -> str | None:
    if isinstance(raw_lang, list):
        raw_lang = raw_lang[0] if raw_lang else None
    if isinstance(raw_lang, str):
        cleaned = raw_lang.strip("<>| ").strip()
        return cleaned or None
    return None


def parse_sensevoice_output(raw_text: str) -> tuple[str, str | None, list[str]]:
    """Strip SenseVoice <|...|> metadata tags into clean text, language, and audio tags."""
    tags = _SENSEVOICE_TAG_RE.findall(raw_text)
    cleaned = _SENSEVOICE_TAG_RE.sub("", raw_text).strip()
    language: str | None = None
    audio_tags: list[str] = []
    for tag in tags:
        lowered = tag.lower()
        if lowered in _LANG_CODES and language is None:
            language = lowered
        elif lowered not in {"withitn", "woitn"}:
            audio_tags.append(tag)
    return cleaned, language, audio_tags


def available_backends() -> dict[str, bool]:
    """Report which optional inference backends are importable in this environment."""
    return {
        "sherpa_onnx": importlib.util.find_spec("sherpa_onnx") is not None,
        "mlx_audio": importlib.util.find_spec("mlx_audio") is not None,
        "faster_whisper": importlib.util.find_spec("faster_whisper") is not None,
        "huggingface_hub": importlib.util.find_spec("huggingface_hub") is not None,
    }


class EngineManager:
    """Loads at most one local ASR model at a time to stay within 8 GiB RAM budgets."""

    def __init__(self, cache_dir: Path | None = None) -> None:
        self._cache_dir = cache_dir or resolve_cache_dir()
        self._lock = threading.Lock()
        self._loaded_model_id: str | None = None
        self._loaded_engine: object | None = None

    @property
    def loaded_model_id(self) -> str | None:
        return self._loaded_model_id

    def transcribe(
        self,
        model_id: str,
        audio: DecodedAudio,
        language: str | None = None,
        prompt: str | None = None,
    ) -> TranscriptionOutput:
        if model_id not in MODEL_CATALOG or model_id == "silero-vad":
            raise ValueError(f"Unsupported ASR model: {model_id}")

        spec = MODEL_CATALOG[model_id]
        start = time.perf_counter()
        with self._lock:
            engine = self._get_or_load(model_id)
            if spec.runtime == "sherpa-onnx":
                text, detected_lang, tags = self._run_sensevoice(engine, audio)
            elif spec.runtime == "mlx-audio":
                text, detected_lang, tags = self._run_mlx_audio(model_id, engine, audio, language, prompt)
            elif spec.runtime == "faster-whisper":
                text, detected_lang, tags = self._run_faster_whisper(engine, audio, language, prompt)
            else:
                raise ValueError(f"No runner implemented for runtime: {spec.runtime}")

        elapsed_ms = round((time.perf_counter() - start) * 1000.0, 2)
        return TranscriptionOutput(
            text=text,
            language=detected_lang or language,
            audio_tags=tags,
            model=model_id,
            latency_ms=elapsed_ms,
            duration_seconds=round(audio.duration_seconds, 3),
        )

    def _get_or_load(self, model_id: str) -> object:
        if self._loaded_model_id == model_id and self._loaded_engine is not None:
            return self._loaded_engine

        # Release previous model before loading a new one so 8 GiB machines stay safe.
        self._loaded_engine = None
        self._loaded_model_id = None

        spec = MODEL_CATALOG[model_id]
        model_dir = ensure_model(model_id, self._cache_dir)
        if spec.runtime == "sherpa-onnx":
            engine = self._load_sensevoice(model_dir)
        elif spec.runtime == "mlx-audio":
            engine = self._load_mlx_audio(model_id, model_dir)
        elif spec.runtime == "faster-whisper":
            engine = self._load_faster_whisper(model_dir)
        else:
            raise ValueError(f"Unsupported ASR runtime: {spec.runtime}")

        self._loaded_model_id = model_id
        self._loaded_engine = engine
        return engine

    def _load_sensevoice(self, model_dir: Path) -> object:
        try:
            import sherpa_onnx
        except ImportError as exc:
            raise RuntimeError(
                "sherpa-onnx is not installed. Run: uv sync --extra sherpa"
            ) from exc

        return sherpa_onnx.OfflineRecognizer.from_sense_voice(
            model=str(model_dir / "model.int8.onnx"),
            tokens=str(model_dir / "tokens.txt"),
            num_threads=2,
            use_itn=True,
            provider="cpu",
        )

    def _run_sensevoice(
        self,
        recognizer: object,
        audio: DecodedAudio,
    ) -> tuple[str, str | None, list[str]]:
        stream = recognizer.create_stream()  # type: ignore[attr-defined]
        stream.accept_waveform(audio.sample_rate, audio.samples)
        recognizer.decode_stream(stream)  # type: ignore[attr-defined]
        raw_text = getattr(stream.result, "text", "") or ""
        cleaned, detected_lang, tags = parse_sensevoice_output(raw_text)
        if detected_lang is None:
            lang_attr = getattr(stream.result, "lang", "") or ""
            detected_lang = lang_attr.strip("<>|") or None
        return cleaned, detected_lang, tags

    def _load_mlx_audio(self, model_id: str, model_dir: Path) -> object:
        try:
            from mlx_audio.stt import load as load_stt_model
        except ImportError as exc:
            raise RuntimeError(
                "mlx-audio is not installed. Run: uv sync --extra mlx"
            ) from exc

        model_type_map = {
            "qwen3-asr-0.6b": "qwen3_asr",
            "fun-asr-nano": "fun_asr_nano",
            "whisper-large-v3-turbo": "whisper",
        }
        explicit_type = model_type_map.get(model_id)
        if explicit_type:
            return load_stt_model(str(model_dir), model_type=explicit_type)
        return load_stt_model(str(model_dir))

    def _run_mlx_audio(
        self,
        model_id: str,
        model: object,
        audio: DecodedAudio,
        language: str | None,
        prompt: str | None,
    ) -> tuple[str, str | None, list[str]]:
        kwargs: dict[str, object] = {}
        clean_lang = language.strip() if language else ""
        clean_prompt = prompt.strip() if prompt else ""

        if model_id == "qwen3-asr-0.6b":
            if clean_lang:
                kwargs["language"] = _QWEN3_LANGUAGE_MAP.get(clean_lang.lower(), clean_lang)
            if clean_prompt:
                kwargs["system_prompt"] = clean_prompt
        elif model_id == "fun-asr-nano":
            if clean_lang:
                kwargs["language"] = _QWEN3_LANGUAGE_MAP.get(clean_lang.lower(), clean_lang)
            if clean_prompt:
                kwargs["context"] = clean_prompt
        elif model_id == "whisper-large-v3-turbo":
            if clean_lang:
                kwargs["language"] = clean_lang
            if clean_prompt:
                kwargs["initial_prompt"] = clean_prompt

        result = model.generate(audio.samples, **kwargs)  # type: ignore[attr-defined]
        if isinstance(result, list):
            text = " ".join(getattr(item, "text", str(item)).strip() for item in result).strip()
            lang = _normalize_language(getattr(result[0], "language", language)) if result else _normalize_language(language)
            return text, lang, []

        text = getattr(result, "text", str(result)).strip()
        lang = _normalize_language(getattr(result, "language", language))
        return text, lang, []

    def _load_faster_whisper(self, model_dir: Path) -> object:
        try:
            from faster_whisper import WhisperModel
        except ImportError as exc:
            raise RuntimeError(
                "faster-whisper is not installed. Run: uv sync --extra whisper"
            ) from exc

        return WhisperModel(str(model_dir), device="cpu", compute_type="int8")

    def _run_faster_whisper(
        self,
        model: object,
        audio: DecodedAudio,
        language: str | None,
        prompt: str | None,
    ) -> tuple[str, str | None, list[str]]:
        segments, info = model.transcribe(  # type: ignore[attr-defined]
            audio.samples,
            language=language,
            initial_prompt=prompt,
            vad_filter=False,
        )
        text = "".join(seg.text for seg in segments).strip()
        return text, getattr(info, "language", language), []
