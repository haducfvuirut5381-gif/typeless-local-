#!/usr/bin/env python3
"""End-to-end smoke test for TypelessLocal MLX ASR + AI Polish engine."""

import json
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "engine"))

from server import DEFAULT_ASR_MODEL, DEFAULT_POLISH_MODEL, LocalEngine


def main() -> None:
    audio_path = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("/tmp/typeless_test.wav")
    if not audio_path.exists():
        print(f"Missing audio file: {audio_path}", file=sys.stderr)
        sys.exit(1)

    engine = LocalEngine(
        asr_model_id=DEFAULT_ASR_MODEL,
        polish_model_id=DEFAULT_POLISH_MODEL,
        use_hf_mirror=True,
    )

    print("1. Loading ASR & Polish models (downloads to ~/.cache/huggingface on first run)...", flush=True)
    t0 = time.perf_counter()
    engine.ensure_asr_loaded()
    engine.ensure_polish_loaded()
    print(f"   Models loaded in {time.perf_counter() - t0:.1f}s", flush=True)

    print(f"2. Transcribing + Polishing {audio_path}...", flush=True)
    res = engine.transcribe(
        audio_path=audio_path,
        language="auto",
        polish=True,
        polish_style="clean",
        hotwords=["Typeless", "Apple Silicon", "MLX"],
    )
    print(json.dumps(res, ensure_ascii=False, indent=2), flush=True)

    print("3. Testing standalone bilingual polish with filler words & self-correction...", flush=True)
    sample_raw = "嗯那个就是说我们明天下午三点不对四点开个会讨论一下 Typeless 和 MLX 的架构设计 um basically make sure it works offline"
    polished, polish_ms = engine.polish_text(
        sample_raw,
        polish_style="clean",
        hotwords=["Typeless", "MLX"],
    )
    print(f"   Raw     : {sample_raw}", flush=True)
    print(f"   Polished: {polished} ({polish_ms}ms)", flush=True)


if __name__ == "__main__":
    main()
