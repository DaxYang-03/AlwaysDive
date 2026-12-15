"""AlwaysDive local ASR and VAD FastAPI sidecar server."""

from __future__ import annotations

import argparse
import asyncio
import os
from pathlib import Path

from fastapi import FastAPI, File, Form, HTTPException, UploadFile
from fastapi.responses import PlainTextResponse
from pydantic import BaseModel

# Inject native OS trust store on standalone Python builds (e.g. uv macOS CPython) when no explicit CA file is set.
if not os.environ.get("SSL_CERT_FILE"):
    try:
        import truststore

        truststore.inject_into_ssl()
    except Exception:
        pass

from alwaysdive_asr.audio import decode_wav_bytes
from alwaysdive_asr.engines import EngineManager, available_backends
from alwaysdive_asr.models import (
    MODEL_CATALOG,
    ensure_model,
    list_models_status,
    resolve_cache_dir,
)
from alwaysdive_asr.vad import LocalVADService


class EnsureModelRequest(BaseModel):
    model: str = "sensevoice-small"


def create_app(cache_dir: Path | None = None) -> FastAPI:
    resolved_cache = cache_dir or resolve_cache_dir()
    engine_manager = EngineManager(cache_dir=resolved_cache)
    vad_service = LocalVADService(cache_dir=resolved_cache)

    app = FastAPI(title="AlwaysDive Local ASR Runtime", version="0.1.0")

    @app.get("/health")
    def health() -> dict[str, object]:
        return {
            "status": "ok",
            "service": "alwaysdive-local-asr",
            "loaded_model": engine_manager.loaded_model_id,
            "cache_dir": str(resolved_cache),
            "backends": available_backends(),
        }

    @app.get("/models")
    def list_models() -> dict[str, object]:
        return {"models": list_models_status(resolved_cache)}

    @app.post("/models/ensure")
    async def ensure_model_endpoint(payload: EnsureModelRequest) -> dict[str, object]:
        if payload.model not in MODEL_CATALOG:
            raise HTTPException(status_code=400, detail=f"Unknown model: {payload.model}")
        try:
            path = await asyncio.to_thread(ensure_model, payload.model, resolved_cache)
        except Exception as exc:
            raise HTTPException(status_code=500, detail=str(exc)) from exc
        return {"status": "ready", "model": payload.model, "local_path": str(path)}

    @app.post("/v1/vad")
    async def run_vad(
        file: UploadFile = File(...),
        threshold: float = Form(0.5),
        min_silence_duration: float = Form(0.45),
        min_speech_duration: float = Form(0.2),
    ) -> dict[str, object]:
        raw = await file.read()
        try:
            decoded = await asyncio.to_thread(decode_wav_bytes, raw)
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc

        report = await asyncio.to_thread(
            vad_service.detect,
            decoded.samples,
            decoded.sample_rate,
            threshold,
            min_silence_duration,
            min_speech_duration,
        )
        return {
            "has_speech": report.has_speech,
            "speech_ratio": report.speech_ratio,
            "engine": report.engine,
            "duration_seconds": round(decoded.duration_seconds, 3),
            "segments": [
                {"start_ms": seg.start_ms, "end_ms": seg.end_ms} for seg in report.segments
            ],
        }

    @app.post("/v1/audio/transcriptions")
    async def transcribe_audio(
        file: UploadFile = File(...),
        model: str = Form("sensevoice-small"),
        language: str | None = Form(None),
        prompt: str | None = Form(None),
        response_format: str = Form("json"),
    ) -> object:
        raw = await file.read()
        try:
            decoded = await asyncio.to_thread(decode_wav_bytes, raw)
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc

        try:
            result = await asyncio.to_thread(
                engine_manager.transcribe,
                model,
                decoded,
                language,
                prompt,
            )
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
        except RuntimeError as exc:
            raise HTTPException(status_code=503, detail=str(exc)) from exc
        except Exception as exc:
            raise HTTPException(status_code=500, detail=f"{type(exc).__name__}: {exc}") from exc

        if response_format == "text":
            return PlainTextResponse(result.text)

        return {
            "text": result.text,
            "language": result.language,
            "audio_tags": result.audio_tags,
            "model": result.model,
            "latency_ms": result.latency_ms,
            "usage": {
                "type": "duration",
                "seconds": max(1, int(round(result.duration_seconds))),
            },
        }

    return app


app = create_app()


def main() -> None:
    import uvicorn

    parser = argparse.ArgumentParser(description="AlwaysDive Local ASR and VAD server")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8765)
    args = parser.parse_args()
    uvicorn.run(create_app(), host=args.host, port=args.port, log_level="info")


if __name__ == "__main__":
    main()
