"""Unit tests for AlwaysDive local ASR and VAD helpers."""

from __future__ import annotations

import io
import math
import tarfile
import tempfile
import unittest
import wave
from pathlib import Path

import numpy as np

from alwaysdive_asr.audio import decode_wav_bytes
from alwaysdive_asr.engines import parse_sensevoice_output
from alwaysdive_asr.models import MODEL_CATALOG, _safe_extract_tar, list_models_status
from alwaysdive_asr.vad import LocalVADService


def _make_wav_bytes(samples: np.ndarray, sample_rate: int = 16000, channels: int = 1) -> bytes:
    pcm = (np.clip(samples, -1.0, 1.0) * 32767.0).astype(np.int16)
    buf = io.BytesIO()
    with wave.open(buf, "wb") as wf:
        wf.setnchannels(channels)
        wf.setsampwidth(2)
        wf.setframerate(sample_rate)
        wf.writeframes(pcm.tobytes())
    return buf.getvalue()


class LocalASRHelperTests(unittest.TestCase):
    def test_decode_and_resample_stereo_48k_to_mono_16k(self) -> None:
        sr = 48000
        t = np.linspace(0.0, 0.5, int(sr * 0.5), endpoint=False, dtype=np.float32)
        mono = 0.25 * np.sin(2.0 * math.pi * 440.0 * t)
        stereo = np.stack([mono, mono], axis=1).reshape(-1)
        wav = _make_wav_bytes(stereo, sample_rate=sr, channels=2)

        decoded = decode_wav_bytes(wav, target_sample_rate=16000)
        self.assertEqual(decoded.sample_rate, 16000)
        self.assertAlmostEqual(decoded.duration_seconds, 0.5, places=2)
        self.assertEqual(decoded.samples.ndim, 1)

    def test_parse_sensevoice_tags(self) -> None:
        raw = "<|zh|><|NEUTRAL|><|Speech|><|withitn|>帮我打开浏览器"
        cleaned, lang, tags = parse_sensevoice_output(raw)
        self.assertEqual(cleaned, "帮我打开浏览器")
        self.assertEqual(lang, "zh")
        self.assertEqual(tags, ["NEUTRAL", "Speech"])

    def test_energy_vad_detects_speech_vs_silence(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            vad = LocalVADService(cache_dir=Path(tmp))
            silence = np.zeros(16000, dtype=np.float32)
            silent_report = vad.detect(silence)
            self.assertFalse(silent_report.has_speech)

            t = np.linspace(0.0, 0.5, 8000, endpoint=False, dtype=np.float32)
            tone = 0.2 * np.sin(2.0 * math.pi * 300.0 * t)
            voiced = np.concatenate([np.zeros(4000, dtype=np.float32), tone, np.zeros(4000, dtype=np.float32)])
            voiced_report = vad.detect(voiced)
            self.assertTrue(voiced_report.has_speech)
            self.assertEqual(len(voiced_report.segments), 1)

    def test_model_catalog_status_reports_uninstalled_in_empty_cache(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            statuses = list_models_status(Path(tmp))
            ids = {item["id"] for item in statuses}
            self.assertIn("sensevoice-small", ids)
            self.assertIn("qwen3-asr-0.6b", ids)
            self.assertIn("silero-vad", ids)
            self.assertTrue(all(item["installed"] is False for item in statuses))
            self.assertIn("fun-asr-nano", MODEL_CATALOG)

    def test_safe_extract_rejects_path_traversal(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            archive_path = Path(tmp) / "evil.tar"
            with tarfile.open(archive_path, "w") as tf:
                info = tarfile.TarInfo(name="../escape.txt")
                payload = b"bad"
                info.size = len(payload)
                tf.addfile(info, io.BytesIO(payload))
            with tarfile.open(archive_path, "r") as tf:
                with self.assertRaises(ValueError):
                    _safe_extract_tar(tf, Path(tmp) / "extract")

    def test_http_endpoints_health_models_and_vad(self) -> None:
        from fastapi.testclient import TestClient

        from server import create_app

        with tempfile.TemporaryDirectory() as tmp:
            client = TestClient(create_app(cache_dir=Path(tmp)))

            health = client.get("/health")
            self.assertEqual(health.status_code, 200)
            self.assertEqual(health.json()["status"], "ok")
            self.assertEqual(health.json()["service"], "alwaysdive-local-asr")

            models = client.get("/models")
            self.assertEqual(models.status_code, 200)
            model_ids = {m["id"] for m in models.json()["models"]}
            self.assertIn("sensevoice-small", model_ids)

            t = np.linspace(0.0, 0.5, 8000, endpoint=False, dtype=np.float32)
            tone = 0.25 * np.sin(2.0 * math.pi * 350.0 * t)
            wav = _make_wav_bytes(tone, sample_rate=16000)

            vad_resp = client.post(
                "/v1/vad",
                files={"file": ("clip.wav", wav, "audio/wav")},
            )
            self.assertEqual(vad_resp.status_code, 200)
            self.assertTrue(vad_resp.json()["has_speech"])

            bad_model = client.post(
                "/v1/audio/transcriptions",
                files={"file": ("clip.wav", wav, "audio/wav")},
                data={"model": "nonexistent-model"},
            )
            self.assertEqual(bad_model.status_code, 400)

    def test_plain_text_response_format(self) -> None:
        from unittest.mock import patch

        from fastapi.testclient import TestClient

        from alwaysdive_asr.engines import EngineManager, TranscriptionOutput
        from server import create_app

        with tempfile.TemporaryDirectory() as tmp:
            client = TestClient(create_app(cache_dir=Path(tmp)))
            wav = _make_wav_bytes(np.zeros(1600, dtype=np.float32), sample_rate=16000)
            fake_out = TranscriptionOutput(
                text="Open Safari",
                language="en",
                audio_tags=[],
                model="sensevoice-small",
                latency_ms=5.0,
                duration_seconds=0.1,
            )
            with patch.object(EngineManager, "transcribe", return_value=fake_out):
                resp = client.post(
                    "/v1/audio/transcriptions",
                    files={"file": ("clip.wav", wav, "audio/wav")},
                    data={"model": "sensevoice-small", "response_format": "text"},
                )
            self.assertEqual(resp.status_code, 200)
            self.assertTrue(resp.headers["content-type"].startswith("text/plain"))
            self.assertEqual(resp.text, "Open Safari")

    def test_partial_hf_download_with_only_config_json_is_not_installed(self) -> None:
        from alwaysdive_asr.models import is_model_installed, model_path

        with tempfile.TemporaryDirectory() as tmp:
            cache = Path(tmp)
            spec = MODEL_CATALOG["qwen3-asr-0.6b"]
            target = model_path(spec, cache)
            target.mkdir(parents=True, exist_ok=True)
            (target / "config.json").write_text("{}", encoding="utf-8")
            self.assertFalse(is_model_installed(spec, cache))
            (target / "model.safetensors").write_bytes(b"stub")
            self.assertTrue(is_model_installed(spec, cache))

    def test_normalize_language_handles_mlx_list_output(self) -> None:
        from alwaysdive_asr.engines import _normalize_language

        self.assertEqual(_normalize_language(["Chinese"]), "Chinese")
        self.assertEqual(_normalize_language(["English", "Chinese"]), "English")
        self.assertEqual(_normalize_language([]), None)
        self.assertEqual(_normalize_language("<|zh|>"), "zh")


if __name__ == "__main__":
    unittest.main()
