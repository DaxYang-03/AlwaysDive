# AlwaysDive Local ASR and VAD Runtime

Lightweight local HTTP sidecar managed by AlwaysDive via `uv`.

## Endpoints

- `GET /health`: Service status, currently loaded model, cache path, and available Python backends.
- `GET /models`: Supported local presets and installation state under `~/Library/Caches/AlwaysDive/models` (or `ALWAYSDIVE_MODEL_DIR`).
- `POST /models/ensure`: Downloads and verifies a preset (`sensevoice-small`, `qwen3-asr-0.6b`, `fun-asr-nano`, `whisper-large-v3-turbo`, `silero-vad`).
- `POST /v1/vad`: Runs Silero VAD v5 (`sherpa-onnx`) with adaptive energy fallback on an uploaded WAV clip.
- `POST /v1/audio/transcriptions`: OpenAI-compatible multipart transcription endpoint returning `text`, `language`, `audio_tags`, `model`, `latency_ms`, and `usage`.

## Quick Start

```bash
cd runtime/local-asr
# Recommended lightweight default (8 GiB VM safe):
uv sync --extra sherpa
uv run python server.py --host 127.0.0.1 --port 8765

# Optional Apple Silicon MLX backend for Qwen3-ASR-0.6B / Fun-ASR-Nano:
uv sync --extra sherpa --extra mlx
```
