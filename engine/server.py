#!/usr/bin/env python3
"""
TypelessLocal - Offline Apple Silicon MLX Speech-to-Text & AI Polish Engine
Supports Chinese, English, and Chinese-English code-switching via Qwen3-ASR (MLX)
and local offline text polishing via Qwen2.5-Instruct (mlx-lm).
"""

from __future__ import annotations

import argparse
import gc
import os
import re
import threading
import time
from pathlib import Path
from typing import Any

import numpy as np
import soundfile as sf
import uvicorn
from fastapi import FastAPI, File, Form, HTTPException, UploadFile
from pydantic import BaseModel, Field

DEFAULT_ASR_MODEL = "mlx-community/Qwen3-ASR-1.7B-4bit"
DEFAULT_POLISH_MODEL = "mlx-community/Qwen2.5-1.5B-Instruct-4bit"
HF_MIRROR_URL = "https://hf-mirror.com"
MODELS_CACHE_DIR = Path.home() / ".cache" / "typeless-local" / "models"


def set_hf_endpoint(use_mirror: bool) -> str:
    """Configure HuggingFace endpoint dynamically (works even after huggingface_hub import)."""
    endpoint = "https://www.modelscope.cn" if use_mirror else "https://huggingface.co"
    if use_mirror:
        os.environ["HF_ENDPOINT"] = HF_MIRROR_URL
        os.environ["HF_HUB_DISABLE_XET"] = "1"
    else:
        os.environ.pop("HF_ENDPOINT", None)
        os.environ.pop("HF_HUB_DISABLE_XET", None)
    try:
        import huggingface_hub.constants as hf_constants

        hf_constants.ENDPOINT = HF_MIRROR_URL if use_mirror else "https://huggingface.co"
        if hasattr(hf_constants, "HF_HUB_DISABLE_XET"):
            hf_constants.HF_HUB_DISABLE_XET = use_mirror
    except Exception:
        pass
    return endpoint


def download_from_modelscope(
    repo_id: str,
    progress_cb: Any = None,
) -> Path:
    """Download a model repo directly from ModelScope CDN into local cache (bypasses SOCKS proxy)."""
    import urllib.parse
    import urllib.request

    local_dir = MODELS_CACHE_DIR / repo_id
    marker_file = local_dir / ".download_complete"
    if marker_file.exists() and (local_dir / "config.json").exists():
        return local_dir

    local_dir.mkdir(parents=True, exist_ok=True)
    # Direct opener (bypasses system proxy so domestic ModelScope CDN runs at full speed)
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    opener.addheaders = [("User-Agent", "TypelessLocal/1.0")]

    api_url = f"https://www.modelscope.cn/api/v1/models/{repo_id}/repo/files?Recursive=True"
    import json

    with opener.open(api_url, timeout=20) as resp:
        payload = json.loads(resp.read().decode("utf-8"))

    if payload.get("Code") != 200:
        raise RuntimeError(f"ModelScope API error for {repo_id}: {payload}")

    files = [
        f
        for f in payload.get("Data", {}).get("Files", [])
        if f.get("Type") == "blob" and not str(f.get("Path", "")).startswith(".")
    ]
    total_bytes = sum(int(f.get("Size", 0)) for f in files)
    downloaded_bytes = 0

    for f in files:
        rel_path = f["Path"]
        expected_size = int(f.get("Size", 0))
        dest = local_dir / rel_path
        dest.parent.mkdir(parents=True, exist_ok=True)

        if dest.exists() and (expected_size == 0 or dest.stat().st_size == expected_size):
            downloaded_bytes += expected_size
            continue

        encoded_path = urllib.parse.quote(rel_path)
        file_url = f"https://www.modelscope.cn/models/{repo_id}/resolve/master/{encoded_path}"
        part_path = dest.with_suffix(dest.suffix + ".part")

        existing = part_path.stat().st_size if part_path.exists() else 0
        if existing > expected_size > 0:
            part_path.unlink(missing_ok=True)
            existing = 0

        req = urllib.request.Request(file_url)
        if existing > 0:
            req.add_header("Range", f"bytes={existing}-")

        file_written = existing
        last_report = 0.0
        with opener.open(req, timeout=60) as resp:
            status = getattr(resp, "status", 200)
            mode = "ab" if (existing > 0 and status == 206) else "wb"
            if mode == "wb":
                file_written = 0
            with open(part_path, mode) as out:
                while True:
                    chunk = resp.read(1024 * 1024)
                    if not chunk:
                        break
                    out.write(chunk)
                    file_written += len(chunk)
                    now = time.monotonic()
                    if progress_cb and (now - last_report >= 0.5):
                        last_report = now
                        progress_cb(downloaded_bytes + file_written, total_bytes)

        part_path.replace(dest)
        downloaded_bytes += max(expected_size, file_written)
        if progress_cb:
            progress_cb(downloaded_bytes, total_bytes)

    marker_file.write_text("ok", encoding="utf-8")
    return local_dir


def detect_display_language(text: str, fallback: str = "中文") -> str:
    """Accurately classify transcript text as 中文 / English / 中英混合."""
    cjk_chars = len(re.findall(r"[\u4e00-\u9fff]", text))
    latin_words = len(re.findall(r"[A-Za-z]{2,}", text))
    if cjk_chars >= 2 and latin_words >= 1:
        return "中英混合"
    if cjk_chars >= 1:
        return "中文"
    if latin_words >= 1:
        return "English"
    return fallback


def preclean_fillers(text: str) -> str:
    """Light, lossless pre-cleanup of obvious speech hesitation tokens before LLM polish."""
    s = text.strip()
    # Leading hesitation interjections like "嗯，", "呃，", "那个，"
    s = re.sub(r"^(?:(?:嗯|呃|啊|哦|唉|那个|就是说)[，,、。.\s]+)+", "", s)
    # Mid-sentence standalone hesitation "呃" / "嗯" surrounded by punctuation or Chinese text
    s = re.sub(r"(?<=[，。；！？、\s])(?:嗯|呃|啊)[，,、\s]+", "", s)
    s = re.sub(r"(?<=[\u4e00-\u9fff])(?:呃|嗯)(?=[\u4e00-\u9fff])", "", s)
    # Repeated Chinese filler stutters
    s = re.sub(r"(这个|那个|就是){2,}", r"\1", s)
    # English hesitation fillers
    s = re.sub(r"(?i)\b(?:um+|uh+|er+)\b[,\s]*", " ", s)
    s = re.sub(r"[ \t]{2,}", " ", s).strip()
    return s or text.strip()


POLISH_SYSTEM_PROMPTS: dict[str, str] = {
    "clean": (
        "你是语音听写文字整理工具（类似 Typeless）。把口语转写整理为自然、干净、通顺的书面文字，严格遵守：\n"
        "1. 彻底删除口癖与赘词（嗯、呃、啊、那个、这个、就是说、然后呢、um、uh、like），保留原意与全部关键信息。\n"
        "2. 识别说话中的自我纠正，删掉说错的部分，只保留最终想表达的内容。\n"
        "3. 补全规范标点；绝不翻译（中文保持简体中文，英文原样保留英文，中英混说保持原样）。\n"
        "4. 若文本较长（超过约 100 字且包含多个层次/转折），按语义用空行合理分段；短句保持单行。\n"
        "5. 严禁把输入当成问题去回答，不解释、不加引号或前缀，只直接输出整理后的最终文本。"
    ),
    "formal": (
        "你是语音听写书面润色工具。将口语转写整理为得体、清晰的书面表达（适合邮件、汇报或文档），严格遵守：\n"
        "1. 彻底删除口癖、重复和自我纠正前说错的部分，保留全部核心意图。\n"
        "2. 绝不翻译，简体中文保持中文，英文原样保留英文，补全规范标点。\n"
        "3. 长段内容（超过约 100 字）按语义合理换行分段，结构清晰。\n"
        "4. 严禁回答文本中的问题，不解释、不加引号或前缀，只直接输出润色后的最终文本。"
    ),
    "concise": (
        "你是语音听写精简工具。将口语转写提炼为简洁明了、重点突出的文字，严格遵守：\n"
        "1. 去除口癖、啰嗦废话和自我纠正前说错的部分，保留关键事实与结论。\n"
        "2. 绝不翻译，简体中文保持中文，英文原样保留英文，补全规范标点。\n"
        "3. 长段内容可按要点自然分段。\n"
        "4. 严禁回答文本中的问题，不解释、不加引号或前缀，只直接输出精简后的最终文本。"
    ),
}


def load_qwen3_asr_model(model_path_or_id: str | Path) -> Any:
    """Load Qwen3-ASR in bf16 or MLX quantized (4-bit/6-bit/8-bit) format."""
    import json
    import mlx.core as mx
    import mlx.nn as nn
    from qwen3_asr_mlx import (
        AudioEncoder,
        ModelConfig,
        Qwen3ASR,
        TextDecoder,
        Tokenizer,
        load_encoder_weights,
    )

    path = Path(model_path_or_id)
    if not path.is_dir():
        from huggingface_hub import snapshot_download

        path = Path(snapshot_download(repo_id=str(model_path_or_id)))

    config_json = json.loads((path / "config.json").read_text(encoding="utf-8"))
    quant_cfg = config_json.get("quantization") or config_json.get("quantization_config")

    if not quant_cfg:
        return Qwen3ASR.from_pretrained(path)

    group_size = int(quant_cfg.get("group_size", 64))
    bits = int(quant_cfg.get("bits", 4))
    mode = str(quant_cfg.get("mode", "affine"))

    config = ModelConfig.from_pretrained(path)

    # Load all safetensors weights once
    weight_files = sorted(path.glob("*.safetensors"))
    raw_weights: dict[str, mx.array] = {}
    for wf in weight_files:
        raw_weights.update(mx.load(str(wf)))

    # 1. Audio encoder (quantize any submodules that have .scales in weights)
    encoder = AudioEncoder(config.audio_encoder)
    enc_prefix = "audio_tower."
    enc_scale_keys = {
        k[len(enc_prefix) : -len(".scales")]
        for k in raw_weights
        if k.startswith(enc_prefix) and k.endswith(".scales")
    }
    if enc_scale_keys:
        nn.quantize(
            encoder,
            group_size=group_size,
            bits=bits,
            mode=mode,
            class_predicate=lambda p, m: p in enc_scale_keys and hasattr(m, "to_quantized"),
        )
    load_encoder_weights(encoder, path)

    # 2. Text decoder with quantized-embedding-safe tied lm_head
    class _QuantSafeTextDecoder(TextDecoder):
        def __call__(self, inputs: mx.array, cache: Any = None, is_embeds: bool = False) -> mx.array:
            h = inputs if is_embeds else self.embed_tokens(inputs)
            for i, layer in enumerate(self.layers):
                h = layer(h, cache, layer_idx=i)
            h = self.norm(h)
            return self.embed_tokens.as_linear(h)

    decoder = _QuantSafeTextDecoder(config.text_decoder)
    dec_prefix = "model."
    dec_scale_keys = {
        k[len(dec_prefix) : -len(".scales")]
        for k in raw_weights
        if k.startswith(dec_prefix) and k.endswith(".scales")
    }
    if dec_scale_keys:
        nn.quantize(
            decoder,
            group_size=group_size,
            bits=bits,
            mode=mode,
            class_predicate=lambda p, m: p in dec_scale_keys and hasattr(m, "to_quantized"),
        )

    mapped_dec = [
        (k[len(dec_prefix) :], v)
        for k, v in raw_weights.items()
        if k.startswith(dec_prefix)
    ]
    decoder.load_weights(mapped_dec)
    mx.eval(decoder.parameters())

    tokenizer = Tokenizer(path)
    return Qwen3ASR(config, encoder, decoder, tokenizer)


class LocalEngine:
    def __init__(self, asr_model_id: str, polish_model_id: str, use_hf_mirror: bool = False):
        self.asr_model_id = asr_model_id
        self.polish_model_id = polish_model_id
        self.use_hf_mirror = use_hf_mirror
        self.hf_endpoint = set_hf_endpoint(use_hf_mirror)

        self._asr_model: Any = None
        self._polish_model: Any = None
        self._polish_tokenizer: Any = None

        self._gpu_lock = threading.Lock()
        self._state_lock = threading.Lock()

        self.loading_state = "idle"  # idle | loading_asr | loading_polish | ready | error
        self.loading_message = "等待加载本地模型..."
        self.last_error: str | None = None

    def _set_state(self, state: str, message: str, error: str | None = None) -> None:
        with self._state_lock:
            self.loading_state = state
            self.loading_message = message
            self.last_error = error
        print(f"[Engine] [{state}] {message}", flush=True)

    def health(self) -> dict[str, Any]:
        with self._state_lock:
            return {
                "status": "ok",
                "asr_model": self.asr_model_id,
                "asr_loaded": self._asr_model is not None,
                "polish_model": self.polish_model_id,
                "polish_loaded": self._polish_model is not None,
                "loading_state": self.loading_state,
                "loading_message": self.loading_message,
                "hf_endpoint": self.hf_endpoint,
                "last_error": self.last_error,
            }

    def _resolve_model_source(self, repo_id: str, stage: str, label: str) -> str:
        """Return a local model directory (downloading via ModelScope if mirror is enabled)."""
        local_dir = MODELS_CACHE_DIR / repo_id
        if (local_dir / ".download_complete").exists() and (local_dir / "config.json").exists():
            return str(local_dir)

        if self.use_hf_mirror:
            short_name = repo_id.split("/")[-1]
            try:
                def _on_progress(done: int, total: int) -> None:
                    if total > 0:
                        pct = min(100, int(done * 100 / total))
                        done_mb = done / (1024 * 1024)
                        total_mb = total / (1024 * 1024)
                        self._set_state(
                            stage,
                            f"正在下载{label} {short_name}: {pct}% ({done_mb:.0f}/{total_mb:.0f} MB)",
                        )

                self._set_state(stage, f"正在通过魔搭高速镜像下载{label} {short_name}...")
                downloaded = download_from_modelscope(repo_id, progress_cb=_on_progress)
                return str(downloaded)
            except Exception as exc:
                print(f"[Engine] ModelScope download failed for {repo_id}, falling back to HuggingFace: {exc}", flush=True)

        return repo_id

    def ensure_asr_loaded(self) -> None:
        if self._asr_model is not None:
            return
        with self._gpu_lock:
            if self._asr_model is not None:
                return
            try:
                short_name = self.asr_model_id.split("/")[-1]
                model_source = self._resolve_model_source(self.asr_model_id, "loading_asr", "语音模型")
                self._set_state("loading_asr", f"正在加载语音模型 {short_name} 到 Apple Silicon GPU...")

                t0 = time.perf_counter()
                model = load_qwen3_asr_model(model_source)
                self._set_state("loading_asr", f"正在预热 Apple Silicon GPU ({short_name})...")
                model.warm_up()
                self._asr_model = model
                elapsed = time.perf_counter() - t0
                self._set_state("ready", f"语音模型已就绪 ({elapsed:.1f}s)")
            except Exception as exc:
                self._set_state("error", f"语音模型加载失败: {exc}", error=str(exc))
                raise

    def ensure_polish_loaded(self) -> None:
        if self._polish_model is not None and self._polish_tokenizer is not None:
            return
        with self._gpu_lock:
            if self._polish_model is not None and self._polish_tokenizer is not None:
                return
            try:
                short_name = self.polish_model_id.split("/")[-1]
                model_source = self._resolve_model_source(self.polish_model_id, "loading_polish", "润色模型")
                self._set_state("loading_polish", f"正在加载本地润色模型 {short_name}...")
                import mlx_lm

                t0 = time.perf_counter()
                model, tokenizer = mlx_lm.load(model_source)
                # Quick 1-token warm-up so the first real polish is instant
                _ = mlx_lm.generate(model, tokenizer, prompt="hi", max_tokens=1, verbose=False)
                self._polish_model = model
                self._polish_tokenizer = tokenizer
                elapsed = time.perf_counter() - t0
                self._set_state("ready", f"语音与润色模型均已就绪 ({elapsed:.1f}s)")
            except Exception as exc:
                self._set_state("error", f"润色模型加载失败: {exc}", error=str(exc))
                raise

    def preload_async(self, include_polish: bool = True) -> None:
        def _worker() -> None:
            try:
                self.ensure_asr_loaded()
                if include_polish:
                    self.ensure_polish_loaded()
            except Exception as exc:
                print(f"[Engine] Preload failed: {exc}", flush=True)

        threading.Thread(target=_worker, daemon=True).start()

    def update_config(
        self,
        asr_model: str | None = None,
        polish_model: str | None = None,
        use_hf_mirror: bool | None = None,
    ) -> None:
        if use_hf_mirror is not None:
            self.use_hf_mirror = use_hf_mirror
            self.hf_endpoint = set_hf_endpoint(use_hf_mirror)

        asr_changed = asr_model is not None and asr_model != self.asr_model_id
        polish_changed = polish_model is not None and polish_model != self.polish_model_id

        with self._gpu_lock:
            if asr_changed and asr_model is not None:
                if self._asr_model is not None:
                    try:
                        self._asr_model.close()
                    except Exception:
                        pass
                    self._asr_model = None
                self.asr_model_id = asr_model

            if polish_changed and polish_model is not None:
                self._polish_model = None
                self._polish_tokenizer = None
                self.polish_model_id = polish_model

            if asr_changed or polish_changed:
                gc.collect()
                try:
                    import mlx.core as mx

                    mx.clear_cache()
                except Exception:
                    pass
                self._set_state("idle", "模型配置已更新，等待重新加载...")

    def _build_asr_context(self, language: str, hotwords: list[str]) -> str:
        clean_words = [w.strip() for w in hotwords if w and w.strip()]
        if language == "en":
            base = "Transcribe accurate English speech with proper technical terms and capitalization."
            if clean_words:
                return f"{base} Vocabulary: {', '.join(clean_words)}."
            return base
        elif language == "zh":
            base = "请使用简体中文准确转写普通话语音，保留其中出现的英文词汇与专有名词。"
            if clean_words:
                return f"{base} 常用词库：{', '.join(clean_words)}。"
            return base
        else:
            base = "请准确转写简体中文、英文及中英混合语音，自然保留英文单词与专业术语。"
            if clean_words:
                return f"{base} 常用词库 / Vocabulary: {', '.join(clean_words)}."
            return base

    def _load_audio_16k(self, audio_path: Path) -> tuple[np.ndarray, float]:
        samples, sr = sf.read(str(audio_path), dtype="float32", always_2d=False)
        if samples.ndim > 1:
            samples = np.mean(samples, axis=1).astype(np.float32)
        if sr != 16_000 and len(samples) > 0:
            # Linear resampling fallback if audio isn't already 16kHz
            target_len = int(round(len(samples) * 16_000 / sr))
            x_old = np.linspace(0.0, 1.0, len(samples), endpoint=False)
            x_new = np.linspace(0.0, 1.0, target_len, endpoint=False)
            samples = np.interp(x_new, x_old, samples).astype(np.float32)
        duration = float(len(samples)) / 16_000.0
        return samples, duration

    def transcribe(
        self,
        audio_path: Path,
        language: str = "auto",
        polish: bool = True,
        polish_style: str = "clean",
        hotwords: list[str] | None = None,
    ) -> dict[str, Any]:
        if not audio_path.exists():
            raise FileNotFoundError(f"Audio file not found: {audio_path}")

        hotwords = hotwords or []
        samples, duration = self._load_audio_16k(audio_path)

        # Quick silence / too-short check
        if duration < 0.15 or len(samples) == 0:
            return {
                "raw_text": "",
                "text": "",
                "language": "Unknown",
                "was_polished": False,
                "asr_ms": 0,
                "polish_ms": 0,
                "total_ms": 0,
                "audio_duration_sec": round(duration, 2),
            }

        rms = float(np.sqrt(np.mean(samples * samples)))
        if rms < 0.0012:
            return {
                "raw_text": "",
                "text": "",
                "language": "Unknown",
                "was_polished": False,
                "asr_ms": 0,
                "polish_ms": 0,
                "total_ms": 0,
                "audio_duration_sec": round(duration, 2),
            }

        self.ensure_asr_loaded()
        lang_hint = None if language in ("auto", "", None) else language
        context = self._build_asr_context(language, hotwords)

        t_asr0 = time.perf_counter()
        with self._gpu_lock:
            result = self._asr_model.transcribe(
                samples,
                language=lang_hint,
                temperature=0.0,
                context=context,
            )
        asr_ms = int((time.perf_counter() - t_asr0) * 1000)

        raw_text = (result.text or "").strip()
        fallback_lang = "中文" if language == "zh" else "English" if language == "en" else (result.language or "中文")
        detected_lang = detect_display_language(raw_text, fallback=fallback_lang)

        final_text = raw_text
        polish_ms = 0
        was_polished = False

        if polish and len(raw_text) >= 3:
            try:
                final_text, polish_ms = self.polish_text(
                    text=raw_text,
                    polish_style=polish_style,
                    hotwords=hotwords,
                )
                detected_lang = detect_display_language(final_text, fallback=detected_lang)
                was_polished = True
            except Exception as exc:
                print(f"[Engine] Polish failed, falling back to raw ASR text: {exc}", flush=True)
                final_text = raw_text
                was_polished = False

        return {
            "raw_text": raw_text,
            "text": final_text,
            "language": detected_lang,
            "was_polished": was_polished,
            "asr_ms": asr_ms,
            "polish_ms": polish_ms,
            "total_ms": asr_ms + polish_ms,
            "audio_duration_sec": round(duration, 2),
        }

    def polish_text(
        self,
        text: str,
        polish_style: str = "clean",
        hotwords: list[str] | None = None,
    ) -> tuple[str, int]:
        raw = preclean_fillers(text)
        if not raw:
            return "", 0

        self.ensure_polish_loaded()

        system_prompt = POLISH_SYSTEM_PROMPTS.get(polish_style, POLISH_SYSTEM_PROMPTS["clean"])
        clean_words = [w.strip() for w in (hotwords or []) if w and w.strip()]
        if clean_words:
            system_prompt += f"\n参考词库（遇到同音或近似词优先采用）：{', '.join(clean_words)}"

        messages = [
            {"role": "system", "content": system_prompt},
            {"role": "user", "content": "嗯那个，明天下午三点，不对，四点我们开个会，就是讨论一下这个项目的进度"},
            {"role": "assistant", "content": "明天下午四点我们开个会，讨论一下项目的进度。"},
            {"role": "user", "content": "呃我觉得这个 API latency 有点高 um we should cache the result"},
            {"role": "assistant", "content": "我觉得这个 API latency 有点高，we should cache the result."},
            {"role": "user", "content": raw},
        ]

        t0 = time.perf_counter()
        with self._gpu_lock:
            import mlx_lm
            from mlx_lm.sample_utils import make_sampler

            prompt = self._polish_tokenizer.apply_chat_template(
                messages,
                tokenize=False,
                add_generation_prompt=True,
            )
            max_tokens = min(1024, max(64, int(len(raw) * 2.2) + 48))
            sampler = make_sampler(temp=0.05)

            output = mlx_lm.generate(
                self._polish_model,
                self._polish_tokenizer,
                prompt=prompt,
                max_tokens=max_tokens,
                sampler=sampler,
                verbose=False,
            )
        polish_ms = int((time.perf_counter() - t0) * 1000)

        cleaned = self._sanitize_polished_output(output, raw)
        return cleaned, polish_ms

    def _sanitize_polished_output(self, output: str, fallback_raw: str) -> str:
        text = output.strip()
        # Strip accidental XML tags or thinking blocks if any
        text = re.sub(r"<think>.*?</think>", "", text, flags=re.DOTALL).strip()
        text = re.sub(r"</?transcript>", "", text).strip()
        # Strip accidental prefix labels
        text = re.sub(r"^(整理后|润色后|输出|结果)[：:]\s*", "", text).strip()
        # Strip matching outer quotes if the model wrapped the whole answer
        if len(text) >= 2 and (
            (text[0] == "「" and text[-1] == "」")
            or (text[0] == '"' and text[-1] == '"')
            or (text[0] == "“" and text[-1] == "”")
        ):
            inner = text[1:-1].strip()
            if inner:
                text = inner

        if not text:
            return fallback_raw
        # Guardrail: if model hallucinated a long chatbot answer instead of polishing
        if len(fallback_raw) >= 6 and len(text) > max(len(fallback_raw) * 2.4 + 30, 120):
            return fallback_raw
        return text


# ---------------------------------------------------------------------------
# FastAPI Application
# ---------------------------------------------------------------------------

app = FastAPI(title="TypelessLocal Engine", version="0.1.0")
engine: LocalEngine | None = None


class TranscribeRequest(BaseModel):
    audio_path: str
    language: str = "auto"
    polish: bool = True
    polish_style: str = "clean"
    hotwords: list[str] = Field(default_factory=list)


class PolishRequest(BaseModel):
    text: str
    polish_style: str = "clean"
    hotwords: list[str] = Field(default_factory=list)


class PreloadRequest(BaseModel):
    include_polish: bool = True


class ConfigRequest(BaseModel):
    asr_model: str | None = None
    polish_model: str | None = None
    use_hf_mirror: bool | None = None


@app.get("/health")
def get_health() -> dict[str, Any]:
    assert engine is not None
    return engine.health()


@app.post("/preload")
def post_preload(req: PreloadRequest) -> dict[str, Any]:
    assert engine is not None
    engine.preload_async(include_polish=req.include_polish)
    return {"ok": True, "health": engine.health()}


@app.post("/config")
def post_config(req: ConfigRequest) -> dict[str, Any]:
    assert engine is not None
    engine.update_config(
        asr_model=req.asr_model,
        polish_model=req.polish_model,
        use_hf_mirror=req.use_hf_mirror,
    )
    return {"ok": True, "health": engine.health()}


@app.post("/transcribe")
def post_transcribe(req: TranscribeRequest) -> dict[str, Any]:
    assert engine is not None
    try:
        return engine.transcribe(
            audio_path=Path(req.audio_path),
            language=req.language,
            polish=req.polish,
            polish_style=req.polish_style,
            hotwords=req.hotwords,
        )
    except FileNotFoundError as exc:
        raise HTTPException(status_code=404, detail=str(exc)) from exc
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc)) from exc


@app.post("/transcribe_upload")
async def post_transcribe_upload(
    file: UploadFile = File(...),
    language: str = Form("auto"),
    polish: bool = Form(True),
    polish_style: str = Form("clean"),
    hotwords: str = Form(""),
) -> dict[str, Any]:
    assert engine is not None
    import tempfile

    suffix = Path(file.filename or "audio.wav").suffix or ".wav"
    with tempfile.NamedTemporaryFile(delete=False, suffix=suffix) as tmp:
        tmp.write(await file.read())
        tmp_path = Path(tmp.name)

    try:
        words = [w.strip() for w in hotwords.split(",") if w.strip()]
        return engine.transcribe(
            audio_path=tmp_path,
            language=language,
            polish=polish,
            polish_style=polish_style,
            hotwords=words,
        )
    finally:
        tmp_path.unlink(missing_ok=True)


@app.post("/polish")
def post_polish(req: PolishRequest) -> dict[str, Any]:
    assert engine is not None
    try:
        polished, ms = engine.polish_text(
            text=req.text,
            polish_style=req.polish_style,
            hotwords=req.hotwords,
        )
        return {"text": polished, "polish_ms": ms}
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc)) from exc


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="TypelessLocal MLX Engine Server")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=18765)
    parser.add_argument("--asr-model", default=DEFAULT_ASR_MODEL)
    parser.add_argument("--polish-model", default=DEFAULT_POLISH_MODEL)
    parser.add_argument("--preload-polish", type=int, default=1)
    parser.add_argument("--use-hf-mirror", action="store_true")
    parser.add_argument("--no-preload", action="store_true")
    return parser.parse_args()


def main() -> None:
    global engine
    args = parse_args()
    use_mirror = args.use_hf_mirror or (os.environ.get("HF_ENDPOINT", "") == HF_MIRROR_URL)
    engine = LocalEngine(
        asr_model_id=args.asr_model,
        polish_model_id=args.polish_model,
        use_hf_mirror=use_mirror,
    )
    if not args.no_preload:
        engine.preload_async(include_polish=bool(args.preload_polish))

    uvicorn.run(app, host=args.host, port=args.port, log_level="warning")


if __name__ == "__main__":
    main()
