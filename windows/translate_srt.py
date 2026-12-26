#!/usr/bin/env python3
"""Translate .srt subtitles with NLLB-200 running on CTranslate2 (Windows/Linux/macOS, offline after first run).

Usage:
  translate_srt.py FILE.srt [FILE.srt ...] [-s en] [-t ko] [-m 600M]

Writes FILE.<target>.srt next to each input. The NLLB model is downloaded and converted to
CTranslate2 (int8) on first use and cached in ./models (override with --model-dir).
"""
import argparse
import re
import sys
from pathlib import Path

# Whisper/ISO 639-1 code -> NLLB (FLORES-200) code
LANGS = {
    "ko": "kor_Hang", "en": "eng_Latn", "ja": "jpn_Jpan", "zh": "zho_Hans", "zh-tw": "zho_Hant",
    "es": "spa_Latn", "fr": "fra_Latn", "de": "deu_Latn", "it": "ita_Latn", "pt": "por_Latn",
    "ru": "rus_Cyrl", "ar": "arb_Arab", "hi": "hin_Deva", "vi": "vie_Latn", "th": "tha_Thai",
    "id": "ind_Latn", "tr": "tur_Latn", "pl": "pol_Latn", "nl": "nld_Latn", "uk": "ukr_Cyrl",
    "sv": "swe_Latn", "cs": "ces_Latn", "el": "ell_Grek", "he": "heb_Hebr", "ms": "zsm_Latn",
}
SIZES = {  # name -> HF repo
    "600M": "facebook/nllb-200-distilled-600M",
    "1.3B": "facebook/nllb-200-distilled-1.3B",
    "3.3B": "facebook/nllb-200-3.3B",
}


def flores(code: str) -> str:
    if code.lower() in LANGS:
        return LANGS[code.lower()]
    if re.fullmatch(r"[a-z]{3}_[A-Z][a-z]{3}", code):  # already an NLLB code
        return code
    sys.exit(f"unknown language '{code}' (use a code like ko/en/ja or an NLLB code like kor_Hang)")


def parse_srt(raw: str):
    cues = []
    for block in raw.replace("\r\n", "\n").split("\n\n"):
        lines = block.split("\n")
        if len(lines) >= 3 and "-->" in lines[1]:
            cues.append([lines[0], lines[1], "\n".join(lines[2:])])
    return cues


def render_srt(cues) -> str:
    return "\n".join(f"{i}\n{t}\n{x}\n" for i, t, x in cues)


class Translator:
    def __init__(self, size: str, model_dir: Path):
        import ctranslate2
        from transformers import AutoTokenizer

        repo = SIZES.get(size, size)
        out = model_dir / (repo.split("/")[-1] + "-ct2-int8")
        if not (out / "model.bin").exists():
            print(f"converting {repo} -> {out} (first run only, downloads the model)")
            from ctranslate2.converters import TransformersConverter
            TransformersConverter(repo).convert(str(out), quantization="int8")
        device = "cuda" if ctranslate2.get_cuda_device_count() > 0 else "cpu"
        print(f"device: {device}")
        self.repo = repo
        self.tok = AutoTokenizer.from_pretrained(repo)
        self.tr = ctranslate2.Translator(str(out), device=device, compute_type="auto")

    def translate(self, texts, src: str, tgt: str, beam: int = 4):
        self.tok.src_lang = src
        # NLLB handles one sentence at a time best: flatten line breaks inside a cue
        flat = [" ".join(t.split()) for t in texts]
        sources = [self.tok.convert_ids_to_tokens(self.tok.encode(t)) if t else [] for t in flat]
        idx = [i for i, s in enumerate(sources) if s]
        res = self.tr.translate_batch([sources[i] for i in idx], target_prefix=[[tgt]] * len(idx),
                                      beam_size=beam, max_batch_size=32)
        out = list(texts)
        for i, r in zip(idx, res):
            toks = r.hypotheses[0][1:]  # drop the target-language prefix token
            out[i] = self.tok.decode(self.tok.convert_tokens_to_ids(toks), skip_special_tokens=True)
        return out


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("files", nargs="+", type=Path)
    ap.add_argument("-s", "--source", default="en", help="source language (default: en)")
    ap.add_argument("-t", "--target", default="ko", help="target language (default: ko)")
    ap.add_argument("-m", "--model", default="600M", help=f"{'/'.join(SIZES)} or HF repo (default: 600M)")
    ap.add_argument("--model-dir", type=Path, default=Path(__file__).parent / "models")
    ap.add_argument("--beam", type=int, default=4)
    a = ap.parse_args()

    src, tgt = flores(a.source), flores(a.target)
    tr = Translator(a.model, a.model_dir)
    for f in a.files:
        cues = parse_srt(f.read_text(encoding="utf-8-sig"))
        if not cues:
            print(f"skip (no cues): {f}", file=sys.stderr)
            continue
        for c, t in zip(cues, tr.translate([c[2] for c in cues], src, tgt, a.beam)):
            c[2] = t
        dest = f.with_suffix(f".{a.target}.srt")
        dest.write_text(render_srt(cues), encoding="utf-8")
        print(f"done: {dest}")


if __name__ == "__main__":
    main()
