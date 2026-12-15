"""Model catalog, cache management, and safe download verification."""

from __future__ import annotations

import os
import platform
import shutil
import ssl
import sys
import tarfile
import tempfile
import urllib.request
from dataclasses import dataclass
from pathlib import Path


DEFAULT_CACHE_DIR = Path.home() / "Library" / "Caches" / "AlwaysDive" / "models"


def is_apple_silicon() -> bool:
    return sys.platform == "darwin" and platform.machine().lower() in ("arm64", "aarch64")


@dataclass(frozen=True)
class ModelSpec:
    model_id: str
    display_name: str
    runtime: str
    required_extra: str
    size_hint_mb: int
    repo_or_url: str
    subdir: str
    required_files: tuple[str, ...]
    archive_format: str | None = None  # "tar.bz2", "file", or "hf"


def _whisper_spec() -> ModelSpec:
    if is_apple_silicon():
        return ModelSpec(
            model_id="whisper-large-v3-turbo",
            display_name="Whisper-large-v3-turbo (MLX)",
            runtime="mlx-audio",
            required_extra="mlx",
            size_hint_mb=1550,
            repo_or_url="mlx-community/whisper-large-v3-turbo",
            subdir="whisper-large-v3-turbo-mlx",
            required_files=("config.json", "weights.safetensors"),
            archive_format="hf",
        )
    return ModelSpec(
        model_id="whisper-large-v3-turbo",
        display_name="Whisper-large-v3-turbo (CTranslate2)",
        runtime="faster-whisper",
        required_extra="whisper",
        size_hint_mb=1550,
        repo_or_url="mobiuslabsgmbh/faster-whisper-large-v3-turbo",
        subdir="whisper-large-v3-turbo-ct2",
        required_files=("config.json", "model.bin"),
        archive_format="hf",
    )


MODEL_CATALOG: dict[str, ModelSpec] = {
    "sensevoice-small": ModelSpec(
        model_id="sensevoice-small",
        display_name="SenseVoice-Small (sherpa-onnx INT8)",
        runtime="sherpa-onnx",
        required_extra="sherpa",
        size_hint_mb=160,
        repo_or_url=(
            "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/"
            "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17.tar.bz2"
        ),
        subdir="sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17",
        required_files=("model.int8.onnx", "tokens.txt"),
        archive_format="tar.bz2",
    ),
    "qwen3-asr-0.6b": ModelSpec(
        model_id="qwen3-asr-0.6b",
        display_name="Qwen3-ASR-0.6B (MLX 8-bit)",
        runtime="mlx-audio",
        required_extra="mlx",
        size_hint_mb=1010,
        repo_or_url="mlx-community/Qwen3-ASR-0.6B-8bit",
        subdir="qwen3-asr-0.6b-mlx",
        required_files=("config.json", "model.safetensors"),
        archive_format="hf",
    ),
    "fun-asr-nano": ModelSpec(
        model_id="fun-asr-nano",
        display_name="Fun-ASR-Nano-2512 (MLX 8-bit)",
        runtime="mlx-audio",
        required_extra="mlx",
        size_hint_mb=1020,
        repo_or_url="mlx-community/Fun-ASR-Nano-2512-8bit",
        subdir="fun-asr-nano-2512-mlx",
        required_files=("config.json", "model.safetensors"),
        archive_format="hf",
    ),
    "whisper-large-v3-turbo": _whisper_spec(),
    "silero-vad": ModelSpec(
        model_id="silero-vad",
        display_name="Silero VAD v5 (ONNX)",
        runtime="sherpa-onnx",
        required_extra="sherpa",
        size_hint_mb=2,
        repo_or_url=(
            "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/"
            "silero_vad.onnx"
        ),
        subdir="silero-vad",
        required_files=("silero_vad.onnx",),
        archive_format="file",
    ),
}


def resolve_cache_dir() -> Path:
    override = os.environ.get("ALWAYSDIVE_MODEL_DIR", "").strip()
    base = Path(override).expanduser() if override else DEFAULT_CACHE_DIR
    base.mkdir(parents=True, exist_ok=True)
    return base


def model_path(spec: ModelSpec, cache_dir: Path | None = None) -> Path:
    base = cache_dir or resolve_cache_dir()
    return base / spec.subdir


def is_model_installed(spec: ModelSpec, cache_dir: Path | None = None) -> bool:
    target = model_path(spec, cache_dir)
    if not target.is_dir():
        return False
    return all((target / rel).exists() for rel in spec.required_files)


def list_models_status(cache_dir: Path | None = None) -> list[dict[str, object]]:
    base = cache_dir or resolve_cache_dir()
    items: list[dict[str, object]] = []
    for spec in MODEL_CATALOG.values():
        path = model_path(spec, base)
        installed = is_model_installed(spec, base)
        items.append(
            {
                "id": spec.model_id,
                "name": spec.display_name,
                "runtime": spec.runtime,
                "required_extra": spec.required_extra,
                "size_hint_mb": spec.size_hint_mb,
                "installed": installed,
                "local_path": str(path),
                "source": spec.repo_or_url,
            }
        )
    return items


def ensure_model(model_id: str, cache_dir: Path | None = None) -> Path:
    """Ensure a catalog model exists on disk, downloading it atomically if missing."""
    if model_id not in MODEL_CATALOG:
        supported = ", ".join(sorted(MODEL_CATALOG.keys()))
        raise ValueError(f"Unknown model '{model_id}'. Supported: {supported}")

    spec = MODEL_CATALOG[model_id]
    base = cache_dir or resolve_cache_dir()
    target = model_path(spec, base)
    if is_model_installed(spec, base):
        return target

    if spec.archive_format == "file":
        _download_single_file(spec.repo_or_url, target / spec.required_files[0])
    elif spec.archive_format == "tar.bz2":
        _download_and_extract_tar_bz2(spec.repo_or_url, base, target)
    elif spec.archive_format == "hf":
        _download_hf_snapshot(spec.repo_or_url, target, spec.required_extra)
    else:
        raise RuntimeError(f"Unsupported archive format: {spec.archive_format}")

    if not is_model_installed(spec, base):
        raise RuntimeError(
            f"Model '{model_id}' download completed but expected files {spec.required_files} were not found in {target}"
        )
    return target


def _build_ssl_context() -> ssl.SSLContext:
    """Use macOS native Security.framework trust store when available, with certifi fallback."""
    explicit_ca = os.environ.get("SSL_CERT_FILE", "").strip()
    if explicit_ca and Path(explicit_ca).is_file():
        return ssl.create_default_context(cafile=explicit_ca)
    try:
        import truststore

        return truststore.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    except Exception:
        pass
    try:
        import certifi

        return ssl.create_default_context(cafile=certifi.where())
    except Exception:
        return ssl.create_default_context()


def _download_url_to_path(url: str, destination: Path) -> None:
    req = urllib.request.Request(url, headers={"User-Agent": "AlwaysDive-LocalASR/0.1"})
    ctx = _build_ssl_context()
    with urllib.request.urlopen(req, context=ctx, timeout=180) as response, destination.open("wb") as out:
        shutil.copyfileobj(response, out, length=1024 * 256)


def _download_single_file(url: str, destination: Path) -> None:
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=destination.parent, delete=False) as tmp:
        tmp_path = Path(tmp.name)
    try:
        _download_url_to_path(url, tmp_path)
        tmp_path.replace(destination)
    except Exception:
        tmp_path.unlink(missing_ok=True)
        raise


def _safe_extract_tar(archive: tarfile.TarFile, dest_dir: Path) -> None:
    resolved_dest = dest_dir.resolve()
    for member in archive.getmembers():
        member_path = (resolved_dest / member.name).resolve()
        if not str(member_path).startswith(str(resolved_dest) + os.sep) and member_path != resolved_dest:
            raise ValueError(f"Unsafe archive path detected: {member.name}")
        if member.issym() or member.islnk():
            raise ValueError(f"Refusing to extract link from archive: {member.name}")
    archive.extractall(path=resolved_dest)


def _download_and_extract_tar_bz2(url: str, base_dir: Path, expected_target: Path) -> None:
    base_dir.mkdir(parents=True, exist_ok=True)
    tmp_dir = Path(tempfile.mkdtemp(prefix="alwaysdive-dl-", dir=base_dir))
    archive_path = tmp_dir / "model.tar.bz2"
    try:
        _download_url_to_path(url, archive_path)
        with tarfile.open(archive_path, "r:bz2") as tf:
            _safe_extract_tar(tf, tmp_dir)

        extracted_candidate = tmp_dir / expected_target.name
        if not extracted_candidate.is_dir():
            subdirs = [p for p in tmp_dir.iterdir() if p.is_dir()]
            if len(subdirs) == 1:
                extracted_candidate = subdirs[0]
            else:
                raise RuntimeError(f"Unexpected archive layout for {url}")

        if expected_target.exists():
            shutil.rmtree(expected_target)
        shutil.move(str(extracted_candidate), str(expected_target))
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)


def _download_hf_snapshot(repo_id: str, destination: Path, extra_name: str) -> None:
    try:
        from huggingface_hub import snapshot_download
    except ImportError as exc:
        raise RuntimeError(
            f"huggingface-hub is required to download {repo_id}. Install with: uv sync --extra {extra_name}"
        ) from exc

    destination.mkdir(parents=True, exist_ok=True)
    snapshot_download(repo_id=repo_id, local_dir=str(destination))
