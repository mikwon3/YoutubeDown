"""Whisper transcription for the Windows build (faster-whisper / CTranslate2: CUDA if present, else CPU)."""
import os
import shutil
import subprocess
import sys
import threading
from pathlib import Path

MODELS = {"tiny": "tiny", "base": "base", "small": "small", "medium": "medium",
          "large": "large-v3", "turbo": "large-v3-turbo"}

_force_cpu = False   # set after a CUDA runtime failure so we fall back to CPU


def _add_cuda_dlls():
    """pip's nvidia-cublas-cu12 / nvidia-cudnn-cu12 put their DLLs under site-packages\\nvidia\\*\\bin."""
    if sys.platform != "win32":
        return
    roots = [Path(sys.prefix) / "Lib" / "site-packages", Path(sys.executable).parent / "_internal"]
    for root in roots:
        for d in (root / "nvidia").glob("*/bin"):
            os.add_dll_directory(str(d))
            os.environ["PATH"] = str(d) + os.pathsep + os.environ.get("PATH", "")


_lock = threading.Lock()   # one transcription at a time: the model is big and CPU/GPU bound
_cache = {}


def ts(sec: float, sep: str) -> str:
    ms = int(round(sec * 1000))
    h, ms = divmod(ms, 3_600_000)
    m, ms = divmod(ms, 60_000)
    s, ms = divmod(ms, 1000)
    return f"{h:02}:{m:02}:{s:02}{sep}{ms:03}"


def write_subs(segments, base: Path, formats):
    if "srt" in formats:
        lines = []
        for i, (a, b, text) in enumerate(segments, 1):
            lines += [str(i), f"{ts(a, ',')} --> {ts(b, ',')}", text, ""]
        base.with_suffix(".srt").write_text("\n".join(lines), encoding="utf-8")
    if "vtt" in formats:
        lines = ["WEBVTT", ""]
        for a, b, text in segments:
            lines += [f"{ts(a, '.')} --> {ts(b, '.')}", text, ""]
        base.with_suffix(".vtt").write_text("\n".join(lines), encoding="utf-8")


def _ffmpeg() -> str:
    here = Path(sys.executable).parent if getattr(sys, "frozen", False) else Path(__file__).parent
    for p in (here / "tools" / "ffmpeg.exe", here / "ffmpeg.exe"):
        if p.exists():
            return str(p)
    return shutil.which("ffmpeg") or "ffmpeg"


def _decode(video: Path):
    """16 kHz mono float32 samples via ffmpeg. Avoids faster-whisper's PyAV decoder, whose newest releases
    no longer match faster-whisper's av.open() call."""
    import numpy as np
    r = subprocess.run([_ffmpeg(), "-v", "error", "-nostdin", "-i", str(video), "-vn", "-ac", "1", "-ar", "16000",
                        "-f", "f32le", "-"], capture_output=True,
                       creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    if r.returncode != 0:
        raise OSError("ffmpeg 오디오 추출 실패: " + r.stderr.decode("utf-8", "replace").strip()[-200:])
    return np.frombuffer(r.stdout, dtype=np.float32)


def _load(name: str):
    if name not in _cache:
        import ctranslate2
        from faster_whisper import WhisperModel
        _add_cuda_dlls()
        cuda = ctranslate2.get_cuda_device_count() > 0 and not _force_cpu
        _cache.clear()   # keep only one model in memory
        _cache[name] = WhisperModel(MODELS.get(name, name), device="cuda" if cuda else "cpu",
                                    compute_type="float16" if cuda else "int8")
    return _cache[name]


def _run(video: Path, model: str, language, task: str, progress, cancelled):
    m = _load(model)
    audio = _decode(video)
    segs, info = m.transcribe(audio, language=language or None, task=task, vad_filter=True)
    progress(0, f"언어: {info.language}")
    out = []
    for s in segs:   # lazy generator: decoding happens while iterating
        if cancelled():
            raise RuntimeError("cancelled")
        if s.no_speech_prob < 0.6 and s.text.strip():
            out.append((s.start, s.end, s.text.strip()))
        if info.duration:
            progress(min(s.end / info.duration, 1.0), f"음성 인식 {int(min(s.end / info.duration, 1.0) * 100)}%")
    return info.language, out


def transcribe(video: Path, model: str, language, task: str, formats, progress, cancelled):
    """Writes <video>.srt/.vtt. progress(fraction, text) is called per segment.
    Returns (detected language, number of segments); raises RuntimeError("cancelled") if cancelled() turns true.
    If the CUDA runtime is unusable (missing cuBLAS/cuDNN DLLs) it retries once on the CPU."""
    global _force_cpu
    with _lock:
        progress(0, "모델 준비 중…")
        try:
            lang, out = _run(video, model, language, task, progress, cancelled)
        except RuntimeError as e:
            if cancelled() or not any(k in str(e).lower() for k in ("cublas", "cudnn", "cuda")):
                raise
            _force_cpu = True
            _cache.clear()
            progress(0, "GPU 사용 불가 – CPU로 전환합니다…")
            lang, out = _run(video, model, language, task, progress, cancelled)
    write_subs(out, video, formats)
    return lang, len(out)
