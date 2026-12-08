#!/usr/bin/env python3
"""Cohere Transcribe 2.0 (Apache-2.0) subtitle generator for YT Down: writes .srt/.vtt next to the video.

Needs torch, torchaudio, transformers>=5.27 and numpy (installed by the app on first use, or by hand) plus ffmpeg on PATH.

  cohere_sub.py VIDEO [VIDEO...] --model DIR [-l ko|en] [-f srt,vtt] [--device auto|cuda|mps|cpu]

Stdout: "device X", "progress N/M" and finally "done (<lang>): <file>.srt" (same shape as whisper_sub.py).
"""
import argparse
import subprocess
import sys
from pathlib import Path

WINDOW_SECONDS = 600     # audio is recognized in windows of at most this length (bounds memory on long recordings)
SEARCH_SECONDS = 20      # a window ends at the quietest moment in the last SEARCH_SECONDS so words are not cut in half
RATE = 16000


def split_windows(audio):
    """[(start_sample, end_sample)] windows no longer than WINDOW_SECONDS, cut at quiet moments."""
    import numpy as np
    size, search, n = WINDOW_SECONDS * RATE, SEARCH_SECONDS * RATE, len(audio)
    windows, start = [], 0
    while start < n:
        end = start + size
        if end >= n:
            windows.append((start, n)); break
        lo = end - search
        frame = RATE // 10
        view = np.abs(audio[lo:end - (end - lo) % frame]).reshape(-1, frame).mean(axis=1)
        end = lo + int(np.argmin(view)) * frame + frame // 2
        windows.append((start, end)); start = end
    return windows


SENTENCE_END = ".?!。？！…"
CLAUSE_END = ",、，;:"


def segment_words(words, max_chars=34, hard_chars=60, gap=0.9):
    """Group word timestamps [{"text", "timestamp": [s, e]}] into subtitle cues."""
    cues, cur = [], []

    def flush():
        if cur:
            text = " ".join(w["text"] for w in cur).strip()
            if text:
                cues.append({"start": round(cur[0]["timestamp"][0], 2), "end": round(cur[-1]["timestamp"][1], 2), "text": text})
            cur.clear()

    for w in words:
        if not w["text"].strip():
            continue
        if cur:
            length = sum(len(x["text"]) for x in cur) + len(cur) - 1
            prev = cur[-1]["text"]
            silence = w["timestamp"][0] - cur[-1]["timestamp"][1]
            if (silence > gap
                    or (prev[-1] in SENTENCE_END and (length >= 12 or silence > 0.4))
                    or (length >= max_chars and prev[-1] in CLAUSE_END)
                    or length + len(w["text"]) + 1 > hard_chars):
                flush()
        cur.append(w)
    flush()
    # a cue must never overlap the next one
    for a, b in zip(cues, cues[1:]):
        if a["end"] > b["start"]:
            a["end"] = b["start"]
    return cues


def ts(sec: float, sep: str) -> str:
    ms = int(round(sec * 1000))
    h, ms = divmod(ms, 3_600_000)
    m, ms = divmod(ms, 60_000)
    s, ms = divmod(ms, 1000)
    return f"{h:02}:{m:02}:{s:02}{sep}{ms:03}"


def write_subs(segments, base: Path, formats):
    if "srt" in formats:
        lines = []
        for i, seg in enumerate(segments, 1):
            lines += [str(i), f"{ts(seg['start'], ',')} --> {ts(seg['end'], ',')}", seg["text"].strip(), ""]
        base.with_suffix(".srt").write_text("\n".join(lines), encoding="utf-8")
    if "vtt" in formats:
        lines = ["WEBVTT", ""]
        for seg in segments:
            lines += [f"{ts(seg['start'], '.')} --> {ts(seg['end'], '.')}", seg["text"].strip(), ""]
        base.with_suffix(".vtt").write_text("\n".join(lines), encoding="utf-8")


def decode(video: Path):
    """16 kHz mono float32 samples via ffmpeg."""
    import numpy as np
    r = subprocess.run(["ffmpeg", "-v", "error", "-nostdin", "-i", str(video), "-vn", "-ac", "1", "-ar", str(RATE), "-f", "f32le", "-"],
                       capture_output=True)
    if r.returncode != 0:
        raise OSError("ffmpeg audio extraction failed: " + r.stderr.decode("utf-8", "replace").strip()[-300:])
    return np.frombuffer(r.stdout, dtype=np.float32)


def load(model_dir: str, device_pref: str = "auto"):
    import torch
    from transformers import AutoModelForSpeechSeq2Seq, AutoProcessor
    # auto: NVIDIA GPU (CUDA), then Apple GPU (MPS), then the CPU
    mps_ok = hasattr(torch.backends, "mps") and torch.backends.mps.is_available()
    if device_pref in ("auto", "cuda") and torch.cuda.is_available():
        device = "cuda"
    elif device_pref in ("auto", "mps") and mps_ok:
        device = "mps"
    else:
        device = "cpu"
    if device == "cuda":
        dtype = torch.bfloat16 if torch.cuda.is_bf16_supported() else torch.float16
    elif device == "mps":
        dtype = torch.bfloat16
    else:
        dtype = torch.float32
    print("device " + device, flush=True)
    processor = AutoProcessor.from_pretrained(model_dir)
    model = AutoModelForSpeechSeq2Seq.from_pretrained(model_dir, dtype=dtype).to(device).eval()
    return torch, processor, model, device, dtype


def recognize(audio, ctx, language, mode="clean"):
    """Subtitle cues [{start, end, text}] for 16 kHz mono float32 audio."""
    torch, processor, model, device, dtype = ctx
    cues = []
    windows = split_windows(audio)
    print(f"progress 0/{len(windows)}", flush=True)
    for index, (lo, hi) in enumerate(windows):
        offset = lo / RATE
        part = audio[lo:hi]
        if len(part) < RATE // 10:
            continue
        inputs = processor.apply_transcription_request(part, language=language, transcript_mode=mode).to(device, dtype=dtype)
        with torch.inference_mode():
            outputs = model.generate(**inputs, return_alignment_logits=True)
        transcripts = processor.decode(outputs.sequences, skip_special_tokens=True)
        aligned = processor.align_word_timestamps(transcripts, outputs.alignment_logits, inputs["attention_mask"],
                                                  language=language, audio_chunk_index=inputs["audio_chunk_index"])
        words = [{"text": c["text"], "timestamp": [c["timestamp"][0] + offset, c["timestamp"][1] + offset]} for c in aligned[0]["chunks"]]
        cues.extend(segment_words(words))
        print(f"progress {index + 1}/{len(windows)}", flush=True)
    return cues


def guess_language(cues):
    """Cohere does not report the language; with 'auto' decide ko/en from the share of Hangul letters."""
    letters = [c for cue in cues for c in cue["text"] if c.isalpha()]
    hangul = sum("\uac00" <= c <= "\ud7a3" for c in letters)
    return "ko" if letters and hangul / len(letters) > 0.3 else "en"


def transcribe_files(videos, model_dir, language, formats, device="auto", overwrite=True, mode="clean"):
    ctx = None
    for video in videos:
        video = Path(video)
        if not overwrite and all(video.with_suffix(f".{f}").exists() for f in formats):
            print(f"skip (subtitle exists): {video.name}")
            continue
        if ctx is None:
            ctx = load(model_dir, device)
        print(f"transcribing: {video.name}", flush=True)
        cues = recognize(decode(video), ctx, language, mode)
        if not cues:
            print(f"no speech detected (silent audio?): {video.name}", file=sys.stderr)
        write_subs(cues, video, formats)
        print(f"done ({language or guess_language(cues)}): {video.with_suffix('.srt').name}", flush=True)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("paths", nargs="+")
    ap.add_argument("--model", required=True, help="folder with the cohere-transcribe-2.0 files")
    ap.add_argument("-l", "--language", default=None, help="ko or en (default: auto)")
    ap.add_argument("-f", "--formats", default="srt")
    ap.add_argument("--device", default="auto", choices=["auto", "cuda", "mps", "cpu"])
    ap.add_argument("--overwrite", action="store_true")
    a = ap.parse_args()
    lang = None if a.language in (None, "", "auto") else a.language
    transcribe_files(a.paths, a.model, lang, [x.strip() for x in a.formats.split(",")], a.device, a.overwrite)
    return 0


if __name__ == "__main__":
    sys.exit(main())
