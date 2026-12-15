"""Pure-Python + NumPy audio decoding and 16 kHz mono resampling helpers."""

from __future__ import annotations

import io
import wave
from dataclasses import dataclass

import numpy as np

TARGET_SAMPLE_RATE = 16000


@dataclass(frozen=True)
class DecodedAudio:
    samples: np.ndarray  # float32 in [-1.0, 1.0], mono
    sample_rate: int
    duration_seconds: float


def decode_wav_bytes(data: bytes, target_sample_rate: int = TARGET_SAMPLE_RATE) -> DecodedAudio:
    """Decode a WAV byte buffer into mono float32 samples resampled to target_sample_rate."""
    if not data:
        raise ValueError("Audio payload is empty")

    with wave.open(io.BytesIO(data), "rb") as wf:
        channels = wf.getnchannels()
        sample_width = wf.getsampwidth()
        sample_rate = wf.getframerate()
        frame_count = wf.getnframes()
        raw_frames = wf.readframes(frame_count)

    if sample_rate <= 0:
        raise ValueError(f"Invalid WAV sample rate: {sample_rate}")
    if channels <= 0:
        raise ValueError(f"Invalid WAV channel count: {channels}")

    samples = _pcm_bytes_to_float32(raw_frames, sample_width)
    if channels > 1:
        trimmed = (samples.size // channels) * channels
        samples = samples[:trimmed].reshape(-1, channels).mean(axis=1)

    if sample_rate != target_sample_rate and samples.size > 0:
        samples = resample_linear(samples, sample_rate, target_sample_rate)
        sample_rate = target_sample_rate

    duration = float(samples.size) / float(sample_rate) if sample_rate > 0 else 0.0
    return DecodedAudio(
        samples=samples.astype(np.float32, copy=False),
        sample_rate=sample_rate,
        duration_seconds=duration,
    )


def _pcm_bytes_to_float32(raw: bytes, sample_width: int) -> np.ndarray:
    if not raw:
        return np.zeros(0, dtype=np.float32)

    if sample_width == 1:
        pcm = np.frombuffer(raw, dtype=np.uint8).astype(np.float32)
        return (pcm - 128.0) / 128.0
    if sample_width == 2:
        pcm = np.frombuffer(raw, dtype=np.int16).astype(np.float32)
        return pcm / 32768.0
    if sample_width == 4:
        pcm = np.frombuffer(raw, dtype=np.int32).astype(np.float32)
        return pcm / 2147483648.0
    raise ValueError(f"Unsupported WAV sample width: {sample_width} bytes")


def resample_linear(samples: np.ndarray, src_rate: int, dst_rate: int) -> np.ndarray:
    """Linearly resample a 1D float32 audio array from src_rate to dst_rate."""
    if src_rate == dst_rate or samples.size == 0:
        return samples.astype(np.float32, copy=False)

    dst_length = max(1, int(round(samples.size * (dst_rate / src_rate))))
    src_positions = np.linspace(0.0, float(samples.size - 1), num=dst_length, dtype=np.float64)
    indices = np.arange(samples.size, dtype=np.float64)
    resampled = np.interp(src_positions, indices, samples.astype(np.float64))
    return resampled.astype(np.float32)
