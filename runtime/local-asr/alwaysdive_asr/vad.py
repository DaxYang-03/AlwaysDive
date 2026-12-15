"""Voice Activity Detection using Silero VAD v5 (sherpa-onnx) with energy fallback."""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path

import numpy as np

from alwaysdive_asr.audio import TARGET_SAMPLE_RATE
from alwaysdive_asr.models import MODEL_CATALOG, is_model_installed, model_path


@dataclass(frozen=True)
class SpeechSpan:
    start_ms: int
    end_ms: int


@dataclass(frozen=True)
class VADReport:
    has_speech: bool
    speech_ratio: float
    segments: list[SpeechSpan]
    engine: str


class LocalVADService:
    """Runs Silero VAD v5 via sherpa-onnx when available, falling back to RMS VAD."""

    def __init__(self, cache_dir: Path | None = None) -> None:
        self._cache_dir = cache_dir

    def detect(
        self,
        samples: np.ndarray,
        sample_rate: int = TARGET_SAMPLE_RATE,
        threshold: float = 0.5,
        min_silence_duration: float = 0.45,
        min_speech_duration: float = 0.2,
    ) -> VADReport:
        if samples.size == 0:
            return VADReport(has_speech=False, speech_ratio=0.0, segments=[], engine="empty")

        spec = MODEL_CATALOG["silero-vad"]
        if is_model_installed(spec, self._cache_dir):
            vad_file = model_path(spec, self._cache_dir) / "silero_vad.onnx"
            try:
                return self._detect_silero(
                    samples=samples,
                    sample_rate=sample_rate,
                    model_file=vad_file,
                    threshold=threshold,
                    min_silence_duration=min_silence_duration,
                    min_speech_duration=min_speech_duration,
                )
            except ImportError:
                pass

        return self._detect_energy_fallback(
            samples=samples,
            sample_rate=sample_rate,
            rms_threshold=max(0.008, threshold * 0.03),
            min_speech_duration=min_speech_duration,
        )

    def _detect_silero(
        self,
        samples: np.ndarray,
        sample_rate: int,
        model_file: Path,
        threshold: float,
        min_silence_duration: float,
        min_speech_duration: float,
    ) -> VADReport:
        import sherpa_onnx

        config = sherpa_onnx.VadModelConfig()
        config.silero_vad.model = str(model_file)
        config.silero_vad.threshold = float(threshold)
        config.silero_vad.min_silence_duration = float(min_silence_duration)
        config.silero_vad.min_speech_duration = float(min_speech_duration)
        config.silero_vad.window_size = 512
        config.sample_rate = sample_rate
        config.num_threads = 1

        vad = sherpa_onnx.VoiceActivityDetector(config, buffer_size_in_seconds=60.0)
        window = 512
        for offset in range(0, samples.size, window):
            chunk = samples[offset : offset + window]
            if chunk.size < window:
                chunk = np.pad(chunk, (0, window - chunk.size))
            vad.accept_waveform(chunk)
        vad.flush()

        spans: list[SpeechSpan] = []
        speech_samples = 0
        while not vad.empty():
            seg = vad.front
            start_sample = int(seg.start)
            seg_len = len(seg.samples)
            speech_samples += seg_len
            spans.append(
                SpeechSpan(
                    start_ms=int(round(start_sample * 1000.0 / sample_rate)),
                    end_ms=int(round((start_sample + seg_len) * 1000.0 / sample_rate)),
                )
            )
            vad.pop()

        ratio = min(1.0, float(speech_samples) / float(samples.size))
        return VADReport(
            has_speech=len(spans) > 0,
            speech_ratio=round(ratio, 4),
            segments=spans,
            engine="silero-vad-v5",
        )

    def _detect_energy_fallback(
        self,
        samples: np.ndarray,
        sample_rate: int,
        rms_threshold: float,
        min_speech_duration: float,
    ) -> VADReport:
        frame_size = max(1, int(sample_rate * 0.032))
        spans: list[SpeechSpan] = []
        active_start: int | None = None
        speech_frames = 0
        total_frames = max(1, (samples.size + frame_size - 1) // frame_size)

        for idx in range(total_frames):
            start = idx * frame_size
            chunk = samples[start : start + frame_size]
            rms = float(np.sqrt(np.mean(np.square(chunk)))) if chunk.size else 0.0
            if rms >= rms_threshold:
                speech_frames += 1
                if active_start is None:
                    active_start = start
            elif active_start is not None:
                self._append_if_long_enough(spans, active_start, start, sample_rate, min_speech_duration)
                active_start = None

        if active_start is not None:
            self._append_if_long_enough(spans, active_start, samples.size, sample_rate, min_speech_duration)

        ratio = float(speech_frames) / float(total_frames)
        return VADReport(
            has_speech=len(spans) > 0,
            speech_ratio=round(ratio, 4),
            segments=spans,
            engine="energy-fallback",
        )

    @staticmethod
    def _append_if_long_enough(
        spans: list[SpeechSpan],
        start_sample: int,
        end_sample: int,
        sample_rate: int,
        min_speech_duration: float,
    ) -> None:
        duration_sec = float(end_sample - start_sample) / float(sample_rate)
        if duration_sec >= min_speech_duration:
            spans.append(
                SpeechSpan(
                    start_ms=int(round(start_sample * 1000.0 / sample_rate)),
                    end_ms=int(round(end_sample * 1000.0 / sample_rate)),
                )
            )
