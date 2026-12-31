#!/usr/bin/env python3
"""iNiRVoice backend — pure Python 3 stdlib audio, hybrid STT, voice memos, commands & TTS."""

from __future__ import annotations

import argparse
import base64
import concurrent.futures
import datetime
import json
import math
import os
import re
import shlex
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import threading
import time
import unicodedata
import urllib.error
import urllib.parse
import urllib.request
import uuid
import wave
from pathlib import Path

DATA_DIR = Path.home() / ".local" / "share" / "inirvoice"
VENV_DIR = DATA_DIR / "venv"
VENV_PY = VENV_DIR / "bin" / "python"
VENV_EDGE_TTS = VENV_DIR / "bin" / "edge-tts"
MODELS_DIR = DATA_DIR / "models"
MEMOS_DIR = DATA_DIR / "memos"
MEMOS_INDEX = MEMOS_DIR / "index.json"
EXPORT_DIR = Path.home() / "Music" / "iNiRVoice"
CONFIG_PATH = Path.home() / ".config" / "inir" / "plugins" / "inirvoice.json"

WHISPER_MODELS = {
    "tiny-q5_1": {
        "file": "ggml-tiny-q5_1.bin",
        "sizeMb": 31,
        "url": "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-tiny-q5_1.bin",
        "label": "Tiny Q5 · Multilingual · Ultra-fast",
        "badge": "Q5 · FAST",
        "recommended": False,
    },
    "tiny": {
        "file": "ggml-tiny.bin",
        "sizeMb": 75,
        "url": "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-tiny.bin",
        "label": "Tiny · Multilingual · Fast",
        "badge": "FULL",
        "recommended": False,
    },
    "base-q5_1": {
        "file": "ggml-base-q5_1.bin",
        "sizeMb": 57,
        "url": "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base-q5_1.bin",
        "label": "Base Q5 · Multilingual · Balanced",
        "badge": "Q5 · BEST",
        "recommended": True,
    },
    "base": {
        "file": "ggml-base.bin",
        "sizeMb": 142,
        "url": "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.bin",
        "label": "Base · Multilingual · Balanced",
        "badge": "FULL",
        "recommended": False,
    },
    "small-q5_1": {
        "file": "ggml-small-q5_1.bin",
        "sizeMb": 181,
        "url": "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small-q5_1.bin",
        "label": "Small Q5 · Multilingual · High accuracy",
        "badge": "Q5 · PRO",
        "recommended": False,
    },
    "small": {
        "file": "ggml-small.bin",
        "sizeMb": 466,
        "url": "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.bin",
        "label": "Small · Multilingual · Full precision",
        "badge": "FULL",
        "recommended": False,
    },
    "medium-q5_0": {
        "file": "ggml-medium-q5_0.bin",
        "sizeMb": 514,
        "url": "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-medium-q5_0.bin",
        "label": "Medium Q5 · Multilingual · Studio",
        "badge": "Q5 · MAX",
        "recommended": False,
    },
    "tiny.en": {
        "file": "ggml-tiny.en.bin",
        "sizeMb": 75,
        "url": "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-tiny.en.bin",
        "label": "Tiny EN · English only · Fast",
        "badge": "EN",
        "recommended": False,
    },
}


def emit(obj: dict) -> None:
    try:
        sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\n")
        sys.stdout.flush()
    except BrokenPipeError:
        pass


def find_whisper_bin() -> str:
    for name in ("whisper-cli", "whisper-cpp", "whisper-main", "whisper"):
        found = shutil.which(name)
        if found:
            return found
    return ""


def find_local_models() -> list[dict]:
    search_dirs = [
        MODELS_DIR,
        Path.home() / ".local" / "share" / "whisper.cpp",
        Path.home() / ".cache" / "whisper",
        Path("/usr/share/whisper.cpp"),
    ]
    found: list[dict] = []
    seen: set[str] = set()
    for d in search_dirs:
        if not d.is_dir():
            continue
        for p in sorted(d.glob("*.bin")):
            key = p.name
            if key in seen or p.stat().st_size < 1_000_000:
                continue
            seen.add(key)
            found.append({
                "name": p.stem.replace("ggml-", ""),
                "file": p.name,
                "path": str(p),
                "sizeMb": round(p.stat().st_size / (1024 * 1024), 1),
            })
    return found


def has_faster_whisper() -> bool:
    try:
        import importlib.util
        return importlib.util.find_spec("faster_whisper") is not None
    except Exception:
        return False


def has_venv_pywhispercpp() -> bool:
    if not VENV_PY.is_file():
        return False
    try:
        r = subprocess.run(
            [str(VENV_PY), "-c", "import pywhispercpp"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=5,
        )
        return r.returncode == 0
    except Exception:
        return False


def find_edge_tts_bin() -> str:
    if VENV_EDGE_TTS.is_file():
        return str(VENV_EDGE_TTS)
    return shutil.which("edge-tts") or ""


def find_piper_voices() -> list[dict]:
    dirs = [
        DATA_DIR / "voices",
        Path.home() / ".local" / "share" / "piper",
        Path.home() / ".local" / "share" / "piper-voices",
        Path("/usr/share/piper-voices"),
    ]
    out: list[dict] = []
    seen: set[str] = set()
    for d in dirs:
        if not d.is_dir():
            continue
        for p in sorted(d.rglob("*.onnx")):
            if p.name in seen:
                continue
            seen.add(p.name)
            out.append({"name": p.stem, "path": str(p)})
    return out


def list_mic_sources() -> list[dict]:
    """List real microphone sources (excluding speaker .monitor loopbacks) via pactl."""
    if not shutil.which("pactl"):
        return []
    try:
        r = subprocess.run(["pactl", "list", "sources"], capture_output=True, text=True, timeout=4)
        if r.returncode != 0:
            return []
        sources: list[dict] = []
        cur: dict = {}
        for line in r.stdout.splitlines():
            if line.startswith("Source #"):
                if cur.get("name") and ".monitor" not in cur["name"]:
                    sources.append(cur)
                cur = {}
            elif "\tName: " in line:
                cur["name"] = line.split("Name: ", 1)[1].strip()
            elif "\tDescription: " in line:
                cur["label"] = line.split("Description: ", 1)[1].strip()
            elif "\tState: " in line:
                cur["state"] = line.split("State: ", 1)[1].strip()
            elif "Mute: " in line:
                cur["muted"] = "yes" in line.lower()
        if cur.get("name") and ".monitor" not in cur["name"]:
            sources.append(cur)
        return sources
    except Exception:
        return []


def _bluetooth_is_a2dp_only(bluez_source_name: str) -> bool:
    """Return True if the Bluetooth card backing `bluez_source_name` is in A2DP (output-only) mode."""
    if not shutil.which("pactl") or "bluez_input." not in bluez_source_name:
        return False
    mac = bluez_source_name.split("bluez_input.", 1)[1].replace(":", "_")
    try:
        r = subprocess.run(["pactl", "list", "cards"], capture_output=True, text=True, timeout=4)
        if r.returncode != 0:
            return False
        in_card = False
        for line in r.stdout.splitlines():
            if line.startswith("Card #"):
                in_card = False
            elif f"bluez_card.{mac}" in line:
                in_card = True
            elif in_card and "Active Profile:" in line:
                prof = line.split("Active Profile:", 1)[1].strip().lower()
                return prof.startswith("a2dp")
    except Exception:
        pass
    return False


def resolve_mic_target(requested: str) -> tuple[str, bool]:
    """Resolve (pw_target_name, is_bluetooth). Smartly bypasses silent A2DP-only bluez_input!"""
    req = (requested or "auto").strip()
    if req and req != "auto":
        return req, ("bluez_" in req)

    if not shutil.which("pactl"):
        return "", False

    try:
        r = subprocess.run(["pactl", "get-default-source"], capture_output=True, text=True, timeout=3)
        default_src = r.stdout.strip() if r.returncode == 0 else ""
    except Exception:
        default_src = ""

    # If default mic is a Bluetooth headset currently in A2DP (high-quality audio, no active HFP mic),
    # automatically fall back to the laptop/USB hardware mic so dictation works instantly without breaking LDAC!
    if default_src.startswith("bluez_input.") and _bluetooth_is_a2dp_only(default_src):
        sources = list_mic_sources()
        non_bt = [s for s in sources if not s.get("name", "").startswith("bluez_") and not s.get("muted", False)]
        # Prefer Digital/Internal/USB mics (e.g., Mic1 / Digital Microphone) over unplugged 3.5mm Stereo Jack (Mic2)
        non_bt.sort(key=lambda s: (
            0 if any(k in (s.get("label", "") + " " + s.get("name", "")).lower() for k in ("usb", "digital", "mic1", "internal", "dmic")) else 1,
            s.get("name", ""),
        ))
        if non_bt:
            return non_bt[0]["name"], False

    return default_src, ("bluez_" in default_src)


def cmd_probe(_args: argparse.Namespace) -> None:
    recorders = [c for c in ("pw-record", "parecord", "arecord") if shutil.which(c)]
    players = [c for c in ("ffplay", "pw-play", "paplay", "aplay") if shutil.which(c)]
    typers = [c for c in ("wtype", "ydotool") if shutil.which(c)]
    tts_engines = []
    piper_bin = shutil.which("piper") or shutil.which("piper-tts") or ""
    piper_voices = find_piper_voices()
    if piper_bin and piper_voices:
        tts_engines.append("piper")
    edge_bin = find_edge_tts_bin()
    if edge_bin:
        tts_engines.append("edge")
    espeak_bin = shutil.which("espeak-ng") or shutil.which("espeak") or ""
    if espeak_bin:
        tts_engines.append("espeak")

    whisper_bin = find_whisper_bin()
    pywhisper = has_venv_pywhispercpp()
    local_models = find_local_models()
    fw = has_faster_whisper()
    local_engine = bool(whisper_bin or pywhisper or fw)

    catalog = []
    installed_files = {m["file"] for m in local_models}
    for key, info in WHISPER_MODELS.items():
        catalog.append({
            "id": key,
            "file": info["file"],
            "sizeMb": info["sizeMb"],
            "label": info["label"],
            "badge": info.get("badge", ""),
            "recommended": bool(info.get("recommended", False)),
            "installed": info["file"] in installed_files,
        })

    emit({
        "ok": True,
        "recorders": recorders,
        "players": players,
        "typers": typers,
        "hasClipboard": bool(shutil.which("wl-copy") and shutil.which("wl-paste")),
        "hasFfmpeg": bool(shutil.which("ffmpeg")),
        "hasMpv": bool(shutil.which("mpv")),
        "whisperBin": whisper_bin,
        "pywhispercpp": pywhisper,
        "fasterWhisper": fw,
        "localEngineInstalled": local_engine,
        "localSttReady": bool(((whisper_bin or pywhisper) and local_models) or fw),
        "localModels": local_models,
        "modelCatalog": catalog,
        "ttsEngines": tts_engines,
        "piperBin": piper_bin,
        "piperVoices": piper_voices,
        "edgeBin": edge_bin,
        "espeakBin": espeak_bin,
        "micSources": list_mic_sources(),
    })


def _open_recorder_cmd(target: str = "", is_bt: bool = False) -> list[str]:
    if shutil.which("pw-record"):
        cmd = ["pw-record", "--container=raw", "--format", "s16", "--rate", "16000", "--channels", "1"]
        if is_bt:
            cmd += ["--media-category=Capture", "--media-role=Communication"]
        if target:
            cmd += ["--target", target]
        cmd.append("-")
        return cmd
    if shutil.which("parecord"):
        cmd = ["parecord", "--raw", "--format=s16le", "--rate=16000", "--channels=1"]
        if target:
            cmd += ["-d", target]
        return cmd
    if shutil.which("arecord"):
        return ["arecord", "-q", "-t", "raw", "-f", "S16_LE", "-r", "16000", "-c", "1", "-"]
    return []


def _downsample_waveform(samples: list[float], bars: int = 48) -> list[float]:
    if not samples:
        return [0.05] * bars
    n = len(samples)
    out = []
    for i in range(bars):
        a = int(i * n / bars)
        b = max(a + 1, int((i + 1) * n / bars))
        chunk = samples[a:b]
        val = max(chunk) if chunk else 0.0
        out.append(round(min(1.0, max(0.05, val)), 3))
    return out


def cmd_record(args: argparse.Namespace) -> None:
    target, is_bt = resolve_mic_target(getattr(args, "source", "auto"))
    rec_cmd = _open_recorder_cmd(target, is_bt)
    if not rec_cmd:
        emit({"type": "error", "error": "No audio recorder found (install pipewire/pw-record, parecord or arecord)"})
        return

    out_path = Path(args.out) if args.out else Path(tempfile.gettempdir()) / f"inirvoice-{uuid.uuid4().hex[:8]}.wav"
    out_path.parent.mkdir(parents=True, exist_ok=True)
    max_sec = max(2.0, float(args.max_sec or 120.0))
    auto_silence = float(getattr(args, "auto_stop_silence", 0.0) or 0.0)

    stop_flag = threading.Event()
    cancel_flag = threading.Event()

    def _handle_sig(_s, _f):
        stop_flag.set()

    signal.signal(signal.SIGTERM, _handle_sig)
    signal.signal(signal.SIGINT, _handle_sig)

    def _stdin_reader():
        try:
            for line in sys.stdin:
                cmd = line.strip().lower()
                if cmd in ("stop", "done", "quit"):
                    stop_flag.set()
                    break
                if cmd == "cancel":
                    cancel_flag.set()
                    stop_flag.set()
                    break
        except Exception:
            pass

    t_in = threading.Thread(target=_stdin_reader, daemon=True)
    t_in.start()

    proc = subprocess.Popen(rec_cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    pcm_chunks: list[bytes] = []
    rms_history: list[float] = []
    bar_window: list[float] = [0.05] * 24
    start_t = time.monotonic()
    chunk_bytes = 1600  # 50 ms of 16kHz 16-bit mono PCM (20 Hz level updates)
    heard_speech = False
    last_voice_t = start_t

    try:
        while not stop_flag.is_set():
            if time.monotonic() - start_t >= max_sec:
                break
            data = proc.stdout.read(chunk_bytes) if proc.stdout else b""
            if not data:
                if proc.poll() is not None:
                    break
                continue
            pcm_chunks.append(data)
            n_samples = len(data) // 2
            if n_samples > 0:
                vals = struct.unpack(f"<{n_samples}h", data[: n_samples * 2])
                sq = sum(v * v for v in vals) / n_samples
                # Responsive curve so normal speech (rms ~1200..4500) animates the waveform cleanly
                rms = min(1.0, math.pow(min(1.0, math.sqrt(sq) / 6200.0), 0.78))
                peak = min(1.0, max(abs(v) for v in vals) / 22000.0)
            else:
                rms = 0.0
                peak = 0.0
            rms_history.append(rms)
            bar_window = bar_window[1:] + [round(max(0.05, rms), 3)]
            now_t = time.monotonic()
            if rms >= 0.08 or peak >= 0.12:
                heard_speech = True
                last_voice_t = now_t
            emit({
                "type": "level",
                "rms": round(rms, 3),
                "peak": round(peak, 3),
                "sec": round(now_t - start_t, 2),
                "bars": bar_window,
            })
            if auto_silence >= 0.8 and heard_speech and (now_t - last_voice_t) >= auto_silence and (now_t - start_t) >= 1.2:
                break
    finally:
        try:
            proc.terminate()
            proc.wait(timeout=1.0)
        except Exception:
            try:
                proc.kill()
            except Exception:
                pass

    if cancel_flag.is_set():
        emit({"type": "cancelled"})
        return

    raw = b"".join(pcm_chunks)
    if len(raw) < 1600:
        emit({"type": "error", "error": "Recording too short or microphone silent"})
        return

    # Trim any container header if a fallback recorder emitted one (WAV RIFF or AU .snd)
    if raw[:4] == b"RIFF" and len(raw) > 44:
        raw = raw[44:]
    elif raw[:4] == b".snd" and len(raw) > 24:
        raw = raw[24:]
    if len(raw) % 2 == 1:
        raw = raw[:-1]

    # Gentle gain normalization if microphone recording was quiet (improves Whisper accuracy!)
    n_tot = len(raw) // 2
    if n_tot > 0:
        samples = struct.unpack(f"<{n_tot}h", raw)
        max_amp = max((abs(v) for v in samples), default=0)
        if 400 < max_amp < 14000:
            gain = min(4.5, 22000.0 / max_amp)
            boosted = [max(-32768, min(32767, int(v * gain))) for v in samples]
            raw = struct.pack(f"<{n_tot}h", *boosted)

    with wave.open(str(out_path), "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(16000)
        wf.writeframes(raw)

    duration = round(len(raw) / (16000.0 * 2.0), 2)
    emit({
        "type": "done",
        "path": str(out_path),
        "duration": duration,
        "waveform": _downsample_waveform(rms_history, 48),
    })


_HALLUCINATION_RE = re.compile(
    r"(\[(?:m[uú]sica|music|blank_audio|silencio|silence|applause|aplausos|risas|laughter|sound|sonido|inaudible|noise|ruido)[^\]]*\]"
    r"|\((?:m[uú]sica|music|silencio|silence|aplausos|applause|risas|laughter)[^)]*\)|[♪♫]+)",
    re.IGNORECASE,
)


def _clean_transcript(text: str) -> str:
    cleaned = _HALLUCINATION_RE.sub("", text or "")
    cleaned = re.sub(r"\s+", " ", cleaned).strip()
    return cleaned


def _transcribe_local(audio_path: str, language: str, model_hint: str) -> dict:
    whisper_bin = find_whisper_bin()
    models = find_local_models()
    chosen = ""
    if models:
        chosen = models[0]["path"]
        if model_hint:
            for m in models:
                if model_hint in (m["name"], m["file"], m["path"]):
                    chosen = m["path"]
                    break

    if whisper_bin and chosen:
        cmd = [whisper_bin, "-m", chosen, "-f", audio_path, "-nt", "--no-prints"]
        if language and language != "auto":
            cmd += ["-l", language.split("_")[0].split("-")[0]]
        else:
            cmd += ["-l", "auto"]
        res = subprocess.run(cmd, capture_output=True, text=True, timeout=180)
        if res.returncode != 0:
            err = (res.stderr or res.stdout or "whisper-cli failed").strip()
            return {"ok": False, "error": err[:240]}
        text = " ".join(line.strip() for line in res.stdout.splitlines() if line.strip() and not line.strip().startswith("["))
        return {"ok": True, "provider": "local", "text": text.strip()}

    if has_venv_pywhispercpp() and chosen:
        lang = "" if (not language or language == "auto") else language.split("_")[0].split("-")[0]
        runner = (
            "import json,sys; "
            "from pywhispercpp.model import Model; "
            "m = Model(sys.argv[1], print_realtime=False, print_progress=False, print_timestamps=False, redirect_whispercpp_logs_to=None); "
            "kw = {'language': sys.argv[3]} if sys.argv[3] else {}; "
            "segs = m.transcribe(sys.argv[2], **kw); "
            "txt = ' '.join(s.text.strip() for s in segs if s.text.strip()); "
            "print(json.dumps({'ok': True, 'provider': 'local', 'text': txt}, ensure_ascii=False))"
        )
        res = subprocess.run([str(VENV_PY), "-c", runner, chosen, audio_path, lang], capture_output=True, text=True, timeout=180)
        if res.returncode == 0:
            for line in reversed(res.stdout.splitlines()):
                line = line.strip()
                if line.startswith("{"):
                    try:
                        return json.loads(line)
                    except Exception:
                        pass
        err = (res.stderr or res.stdout or "pywhispercpp failed").strip()
        return {"ok": False, "error": err[:240]}

    if has_faster_whisper():
        try:
            from faster_whisper import WhisperModel
            size = model_hint or "base"
            model = WhisperModel(size, device="cpu", compute_type="int8")
            lang = None if (not language or language == "auto") else language.split("_")[0].split("-")[0]
            segments, _info = model.transcribe(audio_path, language=lang)
            text = " ".join(seg.text.strip() for seg in segments if seg.text.strip())
            return {"ok": True, "provider": "local", "text": text.strip()}
        except Exception as e:
            return {"ok": False, "error": f"faster-whisper error: {e}"}

    return {
        "ok": False,
        "error": "No local Whisper binary/model found. Download a model in Settings or configure Groq/Gemini/OpenAI.",
    }


def _multipart_post(url: str, headers: dict[str, str], fields: dict[str, str], file_field: str, file_path: str) -> dict:
    boundary = f"----iNiRVoice{uuid.uuid4().hex}"
    body = bytearray()
    for k, v in fields.items():
        if not v:
            continue
        body.extend(f"--{boundary}\r\n".encode())
        body.extend(f'Content-Disposition: form-data; name="{k}"\r\n\r\n'.encode())
        body.extend(f"{v}\r\n".encode("utf-8"))

    p = Path(file_path)
    body.extend(f"--{boundary}\r\n".encode())
    body.extend(f'Content-Disposition: form-data; name="{file_field}"; filename="{p.name}"\r\n'.encode())
    body.extend(b"Content-Type: audio/wav\r\n\r\n")
    body.extend(p.read_bytes())
    body.extend(f"\r\n--{boundary}--\r\n".encode())

    req_headers = dict(headers)
    req_headers["Content-Type"] = f"multipart/form-data; boundary={boundary}"
    req = urllib.request.Request(url, data=bytes(body), headers=req_headers, method="POST")
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        detail = e.read().decode("utf-8", errors="replace")[:260]
        return {"error": f"HTTP {e.code}: {detail}"}
    except Exception as e:
        return {"error": str(e)}


def _transcribe_openai_compat(provider: str, url: str, api_key: str, model: str, audio_path: str, language: str) -> dict:
    if not api_key:
        return {"ok": False, "error": f"Missing {provider} API key"}
    fields = {"model": model, "response_format": "json"}
    if language and language != "auto":
        fields["language"] = language.split("_")[0].split("-")[0]
    res = _multipart_post(url, {"Authorization": f"Bearer {api_key}"}, fields, "file", audio_path)
    if "error" in res:
        err = res["error"]
        if isinstance(err, dict):
            err = err.get("message", str(err))
        return {"ok": False, "error": str(err)[:260]}
    return {"ok": True, "provider": provider, "text": str(res.get("text", "")).strip()}


def _transcribe_gemini(api_key: str, model: str, audio_path: str, language: str) -> dict:
    if not api_key:
        return {"ok": False, "error": "Missing Gemini API key"}
    b64 = base64.b64encode(Path(audio_path).read_bytes()).decode("ascii")
    lang_hint = "" if (not language or language == "auto") else f" The spoken language is {language}."
    payload = {
        "contents": [{
            "parts": [
                {
                    "text": (
                        "Transcribe the following audio verbatim. Output ONLY the spoken text with natural "
                        f"punctuation, no quotes, no commentary, no markdown.{lang_hint}"
                    )
                },
                {"inlineData": {"mimeType": "audio/wav", "data": b64}},
            ]
        }],
        "generationConfig": {"temperature": 0.0},
    }
    url = f"https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent?key={api_key}"
    req = urllib.request.Request(
        url,
        data=json.dumps(payload).encode("utf-8"),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            data = json.loads(resp.read().decode("utf-8"))
        parts = data.get("candidates", [{}])[0].get("content", {}).get("parts", [])
        text = " ".join(str(p.get("text", "")).strip() for p in parts if p.get("text")).strip()
        return {"ok": True, "provider": "gemini", "text": text}
    except urllib.error.HTTPError as e:
        detail = e.read().decode("utf-8", errors="replace")[:260]
        return {"ok": False, "error": f"Gemini HTTP {e.code}: {detail}"}
    except Exception as e:
        return {"ok": False, "error": str(e)}


def cmd_transcribe(args: argparse.Namespace) -> None:
    audio_path = args.audio
    if not audio_path or not Path(audio_path).is_file():
        emit({"ok": False, "error": "Audio file not found"})
        return

    provider = (args.provider or "auto").lower()
    language = args.language or "auto"
    model_hint = args.model or ""
    groq_key = os.environ.get("INIRVOICE_GROQ_KEY", "").strip()
    gemini_key = os.environ.get("INIRVOICE_GEMINI_KEY", "").strip()
    openai_key = os.environ.get("INIRVOICE_OPENAI_KEY", "").strip()

    if provider == "auto":
        if ((find_whisper_bin() or has_venv_pywhispercpp()) and find_local_models()) or has_faster_whisper():
            provider = "local"
        elif groq_key:
            provider = "groq"
        elif gemini_key:
            provider = "gemini"
        elif openai_key:
            provider = "openai"
        else:
            emit({
                "ok": False,
                "error": "No STT backend ready. Install whisper-cli + download a model in Settings, or add a Groq / Gemini / OpenAI key.",
            })
            return

    if provider == "local":
        res = _transcribe_local(audio_path, language, model_hint)
    elif provider == "groq":
        res = _transcribe_openai_compat(
            "groq",
            "https://api.groq.com/openai/v1/audio/transcriptions",
            groq_key,
            model_hint or "whisper-large-v3-turbo",
            audio_path,
            language,
        )
    elif provider == "openai":
        res = _transcribe_openai_compat(
            "openai",
            "https://api.openai.com/openai/v1/audio/transcriptions",
            openai_key,
            model_hint or "gpt-4o-mini-transcribe",
            audio_path,
            language,
        )
    elif provider == "gemini":
        res = _transcribe_gemini(gemini_key, model_hint or "gemini-2.5-flash", audio_path, language)
    else:
        res = {"ok": False, "error": f"Unknown provider: {provider}"}

    if res.get("ok"):
        res["text"] = _clean_transcript(str(res.get("text", "")))
    # Clean up temporary /tmp/inirvoice-*.wav recordings after transcription (never touch saved memos!)
    try:
        p = Path(audio_path)
        if p.parent == Path(tempfile.gettempdir()) and p.name.startswith("inirvoice-") and p.suffix == ".wav":
            p.unlink(missing_ok=True)
    except Exception:
        pass
    emit(res)


def cmd_inject(args: argparse.Namespace) -> None:
    text = os.environ.get("INIRVOICE_TEXT", "") or sys.stdin.read()
    if not text.strip():
        emit({"ok": False, "error": "Empty text"})
        return
    mode = (args.mode or "type").lower()
    copied = False
    typed = False
    method = "none"

    if mode in ("copy", "both") and shutil.which("wl-copy"):
        subprocess.run(["wl-copy", "--"], input=text.encode("utf-8"), check=False)
        copied = True
        method = "wl-copy"

    if mode in ("type", "both"):
        # Brief pause so any floating HUD focus settles back to the user's window
        time.sleep(0.12)
        if shutil.which("wtype"):
            r = subprocess.run(["wtype", "--", text], capture_output=True)
            if r.returncode == 0:
                typed = True
                method = "wtype"
        if not typed and shutil.which("ydotool"):
            r = subprocess.run(["ydotool", "type", "--", text], capture_output=True)
            if r.returncode == 0:
                typed = True
                method = "ydotool"
        if not typed and not copied and shutil.which("wl-copy"):
            subprocess.run(["wl-copy", "--"], input=text.encode("utf-8"), check=False)
            copied = True
            method = "wl-copy"

    emit({"ok": typed or copied, "typed": typed, "copied": copied, "method": method})


def cmd_setup_runtime(_args: argparse.Namespace) -> None:
    try:
        emit({"type": "status", "message": "Creating Python environment..."})
        if not VENV_PY.is_file():
            r = subprocess.run([sys.executable, "-m", "venv", str(VENV_DIR)], capture_output=True, text=True, timeout=120)
            if r.returncode != 0:
                emit({"type": "error", "error": (r.stderr or r.stdout or "venv creation failed")[:220]})
                return
        emit({"type": "status", "message": "Installing Whisper + Edge-TTS..."})
        pip_bin = str(VENV_DIR / "bin" / "pip")
        r = subprocess.run(
            [pip_bin, "install", "--no-cache-dir", "--only-binary=:all:", "pywhispercpp", "edge-tts"],
            capture_output=True,
            text=True,
            timeout=300,
        )
        if r.returncode != 0:
            emit({"type": "error", "error": (r.stderr or r.stdout or "pip install failed")[:240]})
            return
        emit({"type": "done"})
    except Exception as e:
        emit({"type": "error", "error": str(e)})


def cmd_download_model(args: argparse.Namespace) -> None:
    key = args.name
    if key not in WHISPER_MODELS:
        emit({"type": "error", "error": f"Unknown model: {key}"})
        return
    info = WHISPER_MODELS[key]
    MODELS_DIR.mkdir(parents=True, exist_ok=True)
    dest = MODELS_DIR / info["file"]
    tmp = dest.with_suffix(".bin.part")
    stop_flag = threading.Event()

    def _on_cancel(_sig, _frame) -> None:
        stop_flag.set()

    signal.signal(signal.SIGTERM, _on_cancel)
    signal.signal(signal.SIGINT, _on_cancel)

    emit({
        "type": "progress",
        "pct": 0,
        "mb": 0.0,
        "totalMb": float(info["sizeMb"]),
        "speedKbs": 0,
        "stage": "connecting",
    })

    try:
        # Resolve final CDN redirect URL & check Range support
        final_url = info["url"]
        total = int(info["sizeMb"] * 1024 * 1024)
        supports_range = False
        try:
            hreq = urllib.request.Request(final_url, method="HEAD", headers={"User-Agent": "iNiRVoice/1.0"})
            with urllib.request.urlopen(hreq, timeout=20) as hresp:
                final_url = hresp.url
                cl = hresp.headers.get("Content-Length")
                if cl and cl.isdigit():
                    total = int(cl)
                supports_range = "bytes" in (hresp.headers.get("Accept-Ranges") or "").lower()
        except Exception:
            pass

        t_start = time.monotonic()
        lock = threading.Lock()
        state = {"done": 0, "last_emit": 0.0}

        def _report(force: bool = False) -> None:
            now = time.monotonic()
            if not force and (now - state["last_emit"]) < 0.22:
                return
            state["last_emit"] = now
            dt = max(0.2, now - t_start)
            done = state["done"]
            emit({
                "type": "progress",
                "pct": min(99, int(done * 100 / max(1, total))),
                "mb": round(done / (1024 * 1024), 1),
                "totalMb": round(total / (1024 * 1024), 1),
                "speedKbs": int((done / 1024.0) / dt),
                "stage": "downloading",
            })

        if supports_range and total > 2 * 1024 * 1024:
            # 6-connection parallel Range download in 2 MB slices (4-6x faster on HuggingFace Xet CDN!)
            with open(tmp, "wb") as f:
                f.truncate(total)
            slice_sz = 2 * 1024 * 1024
            ranges = [(s, min(total - 1, s + slice_sz - 1)) for s in range(0, total, slice_sz)]

            def _fetch_slice(seg: tuple[int, int]) -> None:
                s, e = seg
                for attempt in range(3):
                    if stop_flag.is_set():
                        return
                    try:
                        req = urllib.request.Request(
                            final_url,
                            headers={"User-Agent": "iNiRVoice/1.0", "Range": f"bytes={s}-{e}"},
                        )
                        offset = s
                        with urllib.request.urlopen(req, timeout=25) as resp:
                            with open(tmp, "r+b") as out:
                                out.seek(offset)
                                while not stop_flag.is_set():
                                    chunk = resp.read(64 * 1024)
                                    if not chunk:
                                        break
                                    out.write(chunk)
                                    offset += len(chunk)
                                    with lock:
                                        state["done"] += len(chunk)
                                        _report()
                        return
                    except Exception:
                        if attempt == 2:
                            raise
                        time.sleep(0.5 * (attempt + 1))

            with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
                futs = [pool.submit(_fetch_slice, rg) for rg in ranges]
                for f in futs:
                    f.result()
        else:
            req = urllib.request.Request(final_url, headers={"User-Agent": "iNiRVoice/1.0"})
            with urllib.request.urlopen(req, timeout=30) as resp:
                cl = resp.headers.get("Content-Length")
                if cl and cl.isdigit():
                    total = int(cl)
                with open(tmp, "wb") as out:
                    while not stop_flag.is_set():
                        chunk = resp.read(64 * 1024)
                        if not chunk:
                            break
                        out.write(chunk)
                        state["done"] += len(chunk)
                        _report()

        if stop_flag.is_set():
            tmp.unlink(missing_ok=True)
            emit({"type": "cancelled"})
            return

        tmp.replace(dest)
        emit({"type": "done", "id": key, "path": str(dest)})
    except Exception as e:
        try:
            tmp.unlink(missing_ok=True)
        except Exception:
            pass
        emit({"type": "error", "error": str(e)[:220]})


def cmd_delete_model(args: argparse.Namespace) -> None:
    key = (args.name or "").strip()
    info = WHISPER_MODELS.get(key)
    if not info:
        emit({"ok": False, "error": f"Unknown model: {key}"})
        return
    target = MODELS_DIR / info["file"]
    deleted = False
    if target.is_file():
        target.unlink(missing_ok=True)
        deleted = True
    emit({"ok": True, "id": key, "deleted": deleted})


def _load_memos() -> list[dict]:
    MEMOS_DIR.mkdir(parents=True, exist_ok=True)
    if not MEMOS_INDEX.is_file():
        return []
    try:
        data = json.loads(MEMOS_INDEX.read_text(encoding="utf-8"))
        out = []
        for m in data:
            p = Path(m.get("path", ""))
            if not p.is_file():
                continue
            m.setdefault("pinned", False)
            m.setdefault("tag", "note")
            m["sizeKb"] = round(p.stat().st_size / 1024.0, 1)
            out.append(m)
        out.sort(key=lambda x: (0 if x.get("pinned") else 1, -float(x.get("createdTs", 0))))
        return out
    except Exception:
        return []


def _memos_stats(items: list[dict]) -> dict:
    tot_dur = round(sum(float(m.get("duration", 0)) for m in items), 1)
    tot_kb = sum(float(m.get("sizeKb", 0)) for m in items)
    return {
        "count": len(items),
        "totalDuration": tot_dur,
        "totalMb": round(tot_kb / 1024.0, 2),
        "pinnedCount": sum(1 for m in items if m.get("pinned")),
        "transcribedCount": sum(1 for m in items if (m.get("transcript") or "").strip()),
    }


def _save_memos(items: list[dict]) -> None:
    MEMOS_DIR.mkdir(parents=True, exist_ok=True)
    MEMOS_INDEX.write_text(json.dumps(items, ensure_ascii=False, indent=2), encoding="utf-8")


def cmd_memos(args: argparse.Namespace) -> None:
    action = args.action
    items = _load_memos()

    if action == "list":
        emit({"ok": True, "memos": items, "stats": _memos_stats(items)})
        return

    if action == "save":
        src = Path(args.audio or "")
        if not src.is_file():
            emit({"ok": False, "error": "Source wav missing"})
            return
        memo_id = f"memo-{datetime.datetime.now().strftime('%Y%m%d-%H%M%S')}-{uuid.uuid4().hex[:4]}"
        dst = MEMOS_DIR / f"{memo_id}.wav"
        shutil.copy2(src, dst)
        # Clean up temporary /tmp wav copy now that memo is safely saved
        try:
            if src.parent == Path(tempfile.gettempdir()) and src.name.startswith("inirvoice-"):
                src.unlink(missing_ok=True)
        except Exception:
            pass
        try:
            waveform = json.loads(args.waveform or "[]")
        except Exception:
            waveform = [0.2] * 48
        title = (args.title or "").strip() or datetime.datetime.now().strftime("Memo %d/%m %H:%M")
        entry = {
            "id": memo_id,
            "title": title,
            "path": str(dst),
            "createdAt": datetime.datetime.now().strftime("%Y-%m-%d %H:%M"),
            "createdTs": time.time(),
            "duration": round(float(args.duration or 0), 2),
            "transcript": (args.transcript or "").strip(),
            "waveform": waveform[:48],
            "pinned": False,
            "tag": (getattr(args, "tag", "") or "note").strip() or "note",
            "sizeKb": round(dst.stat().st_size / 1024.0, 1),
        }
        items.insert(0, entry)
        items.sort(key=lambda x: (0 if x.get("pinned") else 1, -float(x.get("createdTs", 0))))
        _save_memos(items)
        emit({"ok": True, "memo": entry, "memos": items, "stats": _memos_stats(items)})
        return

    if action == "delete":
        target = args.id or ""
        kept = []
        for m in items:
            if m.get("id") == target:
                try:
                    Path(m.get("path", "")).unlink(missing_ok=True)
                except Exception:
                    pass
            else:
                kept.append(m)
        _save_memos(kept)
        emit({"ok": True, "memos": kept, "stats": _memos_stats(kept)})
        return

    if action == "rename":
        target = args.id or ""
        new_title = (os.environ.get("INIRVOICE_TEXT", "") or (args.title or "")).strip()
        if new_title:
            for m in items:
                if m.get("id") == target:
                    m["title"] = new_title
                    break
            _save_memos(items)
        emit({"ok": True, "memos": items, "stats": _memos_stats(items)})
        return

    if action == "toggle-pin":
        target = args.id or ""
        for m in items:
            if m.get("id") == target:
                m["pinned"] = not bool(m.get("pinned", False))
                break
        items.sort(key=lambda x: (0 if x.get("pinned") else 1, -float(x.get("createdTs", 0))))
        _save_memos(items)
        emit({"ok": True, "memos": items, "stats": _memos_stats(items)})
        return

    if action == "set-tag":
        target = args.id or ""
        tag = (getattr(args, "tag", "") or "note").strip() or "note"
        for m in items:
            if m.get("id") == target:
                m["tag"] = tag
                break
        _save_memos(items)
        emit({"ok": True, "memos": items, "stats": _memos_stats(items)})
        return

    if action == "update-transcript":
        target = args.id or ""
        text = (os.environ.get("INIRVOICE_TEXT", "") or (sys.stdin.read() if args.stdin else (args.transcript or ""))).strip()
        for m in items:
            if m.get("id") == target:
                m["transcript"] = text
                # Auto-suggest clean title from first 5 words if still default "Memo DD/MM HH:MM"
                if text and re.match(r"^Memo \d{2}/\d{2} \d{2}:\d{2}$", str(m.get("title", ""))):
                    words = text.split()[:6]
                    short = " ".join(words).rstrip(".,;:!?")
                    if len(short) >= 4:
                        m["title"] = short[:42]
                break
        _save_memos(items)
        emit({"ok": True, "memos": items, "stats": _memos_stats(items)})
        return

    if action == "export":
        target = args.id or ""
        memo = next((m for m in items if m.get("id") == target), None)
        if not memo:
            emit({"ok": False, "error": "Memo not found"})
            return
        EXPORT_DIR.mkdir(parents=True, exist_ok=True)
        safe = re.sub(r"[^a-zA-Z0-9_-]+", "_", memo["title"]).strip("_") or memo["id"]
        src = Path(memo["path"])
        fmt = (getattr(args, "format", "") or "ogg").lower()
        if fmt == "mp3" and shutil.which("ffmpeg"):
            out_audio = EXPORT_DIR / f"{safe}.mp3"
            subprocess.run(
                ["ffmpeg", "-y", "-i", str(src), "-c:a", "libmp3lame", "-b:a", "128k", str(out_audio)],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False,
            )
        elif fmt == "ogg" and shutil.which("ffmpeg"):
            out_audio = EXPORT_DIR / f"{safe}.ogg"
            subprocess.run(
                ["ffmpeg", "-y", "-i", str(src), "-c:a", "libopus", "-b:a", "96k", str(out_audio)],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False,
            )
        else:
            out_audio = EXPORT_DIR / f"{safe}.wav"
            shutil.copy2(src, out_audio)
        if memo.get("transcript"):
            (EXPORT_DIR / f"{safe}.txt").write_text(memo["transcript"] + "\n", encoding="utf-8")
        emit({"ok": True, "exported": str(out_audio), "stats": _memos_stats(items)})
        return

    if action == "open-exports":
        EXPORT_DIR.mkdir(parents=True, exist_ok=True)
        if shutil.which("xdg-open"):
            subprocess.Popen(["xdg-open", str(EXPORT_DIR)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        emit({"ok": True, "dir": str(EXPORT_DIR)})
        return

    emit({"ok": False, "error": f"Unknown memos action: {action}"})


def _norm(s: str) -> str:
    s = unicodedata.normalize("NFD", s.lower())
    s = "".join(ch for ch in s if unicodedata.category(ch) != "Mn")
    return re.sub(r"[^\w\s]+", " ", s, flags=re.UNICODE).strip()


BUILTIN_COMMANDS: list[tuple[list[str], str, list[str]]] = [
    (
        ["switch to ansi", "ansi family", "cambia a ansi", "pon ansi", "modo ansi",
         "passe a ansi", "wechsel zu ansi", "muda para ansi", "passa a ansi", "включи ansi", "ansiにして", "ansi로", "切换到ansi"],
        "Family → ANSi",
        ["inir", "panelFamily", "set", "ansi"],
    ),
    (
        ["switch to iris", "iris family", "cambia a iris", "pon iris", "modo iris",
         "passe a iris", "wechsel zu iris", "muda para iris", "passa a iris", "включи iris", "irisにして", "iris로", "切换到iris"],
        "Family → iRiS",
        ["inir", "panelFamily", "set", "iris"],
    ),
    (
        ["switch to waffle", "waffle family", "cambia a waffle", "pon waffle", "modo waffle",
         "passe a waffle", "wechsel zu waffle", "muda para waffle", "passa a waffle", "включи waffle"],
        "Family → Waffle",
        ["inir", "panelFamily", "set", "waffle"],
    ),
    (
        ["switch to nihil", "nihil family", "cambia a nihil", "pon nihil", "modo nihil",
         "passe a nihil", "wechsel zu nihil", "muda para nihil", "passa a nihil", "включи nihil"],
        "Family → NiHiL",
        ["inir", "panelFamily", "set", "nihil"],
    ),
    (
        ["switch to material", "material family", "cambia a material", "pon material", "modo material",
         "passe a material", "wechsel zu material", "muda para material", "passa a material"],
        "Family → Material",
        ["inir", "panelFamily", "set", "ii"],
    ),
    (
        ["next family", "cycle family", "siguiente familia", "cambia familia",
         "famille suivante", "nachste familie", "proxima familia", "prossima famiglia",
         "следующая тема", "次のテーマ", "다음 테마", "下一个主题"],
        "Cycle family",
        ["inir", "panelFamily", "cycle"],
    ),
    (
        ["volume up", "louder", "sube volumen", "subir volumen", "mas volumen",
         "monte le volume", "lauter", "aumenta volume", "alza volume",
         "громче", "音量上げて", "볼륨 올려", "调高音量"],
        "Volume +10%",
        ["wpctl", "set-volume", "-l", "1.5", "@DEFAULT_AUDIO_SINK@", "10%+"],
    ),
    (
        ["volume down", "quieter", "baja volumen", "bajar volumen", "menos volumen",
         "baisse le volume", "leiser", "abaixa volume", "abbassa volume",
         "тише", "音量下げて", "볼륨 내려", "调低音量"],
        "Volume -10%",
        ["wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", "10%-"],
    ),
    (
        ["mute", "silencia", "silenciar", "quitar sonido", "sin sonido",
         "muet", "stumm", "muto", "без звука", "ミュート", "음소거", "静音"],
        "Toggle mute",
        ["wpctl", "set-mute", "@DEFAULT_AUDIO_SINK@", "toggle"],
    ),
    (
        ["pause music", "play music", "play pause", "pausa", "pausar", "reproduce", "deten musica",
         "pause", "pausar", "пауза", "一時停止", "일시정지", "暂停"],
        "Media Play/Pause",
        ["inir", "mpris", "playPause"],
    ),
    (
        ["next track", "next song", "skip song", "siguiente cancion", "otra cancion",
         "piste suivante", "nachster titel", "proxima musica", "brano successivo",
         "следующий трек", "次の曲", "다음 곡", "下一首"],
        "Next track",
        ["inir", "mpris", "next"],
    ),
    (
        ["previous track", "previous song", "cancion anterior", "anterior cancion",
         "piste precedente", "vorheriger titel", "musica anterior", "brano precedente",
         "предыдущий трек", "前の曲", "이전 곡", "上一首"],
        "Previous track",
        ["inir", "mpris", "previous"],
    ),
    (
        ["left sidebar", "open left", "panel izquierdo", "barra izquierda",
         "panneau gauche", "linke leiste", "painel esquerdo", "barra sinistra",
         "левая панель", "左サイドバー", "왼쪽 패널", "左侧栏"],
        "Toggle Left Sidebar",
        ["inir", "sidebarLeft", "toggle"],
    ),
    (
        ["right sidebar", "open right", "panel derecho", "barra derecha",
         "panneau droit", "rechte leiste", "painel direito", "barra destra",
         "правая панель", "右サイドバー", "오른쪽 패널", "右侧栏"],
        "Toggle Right Sidebar",
        ["inir", "sidebarRight", "toggle"],
    ),
    (
        ["overview", "vista general", "ventanas", "apercu", "ubersicht", "visao geral",
         "panoramica", "обзор", "オーバービュー", "개요", "概览"],
        "Toggle Overview",
        ["inir", "overview", "toggle"],
    ),
    (
        ["screenshot", "screen snip", "captura de pantalla", "tomar captura",
         "capture d ecran", "bildschirmfoto", "captura de tela", "скриншот",
         "スクリーンショット", "스크린샷", "截图"],
        "Screenshot",
        ["inir", "region", "screenshot"],
    ),
    (
        ["lock screen", "lock", "bloquea pantalla", "bloquear pantalla",
         "verrouiller", "sperren", "bloquear tela", "blocca schermo", "заблокировать", "画面ロック", "화면 잠금", "锁屏"],
        "Lock screen",
        ["inir", "lock", "activate"],
    ),
    (
        ["open terminal", "kitty", "abre terminal", "abrir terminal",
         "ouvre terminal", "terminal offnen", "abrir terminal", "apri terminale", "открой терминал", "ターミナル", "터미널", "打开终端"],
        "Launch terminal",
        ["inir", "terminal"],
    ),
    (
        ["open browser", "open firefox", "abre navegador", "abrir navegador", "abre firefox",
         "ouvre navigateur", "browser offnen", "abrir navegador", "apri browser"],
        "Launch browser",
        ["inir", "browser"],
    ),
    (
        ["open files", "nautilus", "abre archivos", "abrir archivos",
         "ouvre fichiers", "dateien offnen", "abrir arquivos", "apri file"],
        "Launch Files",
        ["gio", "open", str(Path.home())],
    ),
    (["open calendar", "inir calendar", "abre calendario"], "Toggle iNiRCalendar", ["inir", "inircalendar", "toggle"]),
    (["open printer", "inir print", "abre impresora"], "Toggle iNiRPrint", ["inir", "inirprint", "toggle"]),
    (["open phone", "inir connect", "abre telefono"], "Toggle iNiRConnect", ["inir", "inirconnect", "toggle"]),
    (
        ["do not disturb", "silence notifications", "silenciar notificaciones", "silencia notificaciones",
         "no molestar", "ne pas deranger", "nicht storen", "nao perturbe"],
        "Toggle Do Not Disturb",
        ["inir", "notifications", "toggleSilent"],
    ),
    (
        ["clear notifications", "limpiar notificaciones", "borra notificaciones", "limpia notificaciones"],
        "Clear notifications",
        ["inir", "notifications", "clearAll"],
    ),
    (
        ["pomodoro", "start pomodoro", "iniciar pomodoro", "pon pomodoro", "modo pomodoro"],
        "Toggle Pomodoro",
        ["inir", "timer", "pomodoro"],
    ),
    (
        ["dark mode", "modo oscuro", "tema oscuro", "mode sombre", "dunkelmodus"],
        "Dark mode",
        ["inir", "color-mode", "set", "dark"],
    ),
    (
        ["light mode", "modo claro", "tema claro", "mode clair", "hellmodus"],
        "Light mode",
        ["inir", "color-mode", "set", "light"],
    ),
    (
        ["game mode", "modo juego", "modo gaming", "activar modo juego"],
        "Toggle Game Mode",
        ["inir", "gamemode", "toggle"],
    ),
]


SHELL_ACTIONS: dict[str, tuple[str, list[str]]] = {
    # Focus & Notifications
    "dnd_toggle":       ("Toggle Do Not Disturb", ["inir", "notifications", "toggleSilent"]),
    "notif_clear":      ("Clear notifications", ["inir", "notifications", "clearAll"]),
    "pomodoro_toggle":  ("Start / Pause Pomodoro", ["inir", "timer", "pomodoro"]),
    "countdown_5m":     ("Countdown 5 min", ["inir", "timer", "countdown", "300"]),
    "countdown_15m":    ("Countdown 15 min", ["inir", "timer", "countdown", "900"]),
    "countdown_25m":    ("Countdown 25 min", ["inir", "timer", "countdown", "1500"]),
    "stopwatch_toggle": ("Toggle Stopwatch", ["inir", "timer", "stopwatch"]),
    "timer_stop":       ("Stop all timers", ["inir", "timer", "stop"]),
    # Appearance & Modes
    "theme_dark":       ("Dark mode", ["inir", "color-mode", "set", "dark"]),
    "theme_light":      ("Light mode", ["inir", "color-mode", "set", "light"]),
    "theme_toggle":     ("Toggle Dark/Light", ["inir", "color-mode", "set", "toggle"]),
    "gamemode_on":      ("Enable Game Mode", ["inir", "gamemode", "activate"]),
    "gamemode_off":     ("Disable Game Mode", ["inir", "gamemode", "deactivate"]),
    "gamemode_toggle":  ("Toggle Game Mode", ["inir", "gamemode", "toggle"]),
    "family_ii":        ("Family → Material ii", ["inir", "panelFamily", "set", "ii"]),
    "family_ansi":      ("Family → ANSi", ["inir", "panelFamily", "set", "ansi"]),
    "family_iris":      ("Family → iRiS", ["inir", "panelFamily", "set", "iris"]),
    "family_waffle":    ("Family → Waffle", ["inir", "panelFamily", "set", "waffle"]),
    "family_nihil":     ("Family → NiHiL", ["inir", "panelFamily", "set", "nihil"]),
    "family_cycle":     ("Cycle Family", ["inir", "panelFamily", "cycle"]),
    # Audio, Media & Brightness
    "vol_mute":         ("Toggle Mute", ["wpctl", "set-mute", "@DEFAULT_AUDIO_SINK@", "toggle"]),
    "vol_up":           ("Volume +10%", ["wpctl", "set-volume", "-l", "1.5", "@DEFAULT_AUDIO_SINK@", "10%+"]),
    "vol_down":         ("Volume -10%", ["wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", "10%-"]),
    "vol_30":           ("Volume 30%", ["wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", "30%"]),
    "vol_50":           ("Volume 50%", ["wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", "50%"]),
    "vol_80":           ("Volume 80%", ["wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", "80%"]),
    "mic_mute":         ("Toggle Mic Mute", ["inir", "audio", "micMute"]),
    "media_playpause":  ("Media Play/Pause", ["inir", "mpris", "playPause"]),
    "media_next":       ("Next Track", ["inir", "mpris", "next"]),
    "media_prev":       ("Previous Track", ["inir", "mpris", "previous"]),
    "ytmusic_play":     ("YtMusic Play/Pause", ["inir", "ytmusic", "playPause"]),
    "ytmusic_stop":     ("YtMusic Stop", ["inir", "ytmusic", "stop"]),
    "stop_bg_media":    ("Stop Background Media", [sys.executable, "-B", str(Path(__file__).resolve()), "stop-bg-media"]),
    "bright_30":        ("Brightness 30%", ["inir", "brightness", "set", "30"]),
    "bright_70":        ("Brightness 70%", ["inir", "brightness", "set", "70"]),
    "bright_100":       ("Brightness 100%", ["inir", "brightness", "set", "100"]),
    # Panels & Tools
    "overview":         ("Toggle Overview", ["inir", "overview", "toggle"]),
    "sidebar_left":     ("Toggle Left Sidebar", ["inir", "sidebarLeft", "toggle"]),
    "sidebar_right":    ("Toggle Right Sidebar", ["inir", "sidebarRight", "toggle"]),
    "clipboard":        ("Clipboard History", ["inir", "clipboard", "toggle"]),
    "screenshot":       ("Region Screenshot", ["inir", "region", "screenshot"]),
    "record_toggle":    ("Screen Record Toggle", ["inir", "record", "toggle"]),
    "color_picker":     ("Color Picker", ["inir", "color-picker"]),
    "wallpaper_picker": ("Wallpaper Selector", ["inir", "wallpaper-selector", "toggle"]),
    "lock":             ("Lock Screen", ["inir", "lock", "activate"]),
    "open_calendar":    ("Toggle iNiRCalendar", ["inir", "inircalendar", "toggle"]),
    "open_print":       ("Toggle iNiRPrint", ["inir", "inirprint", "toggle"]),
    "open_connect":     ("Toggle iNiRConnect", ["inir", "inirconnect", "toggle"]),
}


_DESKTOP_FIELD_CODES_RE = re.compile(r"\s+%[fFuUdDnNickvm]")


def cmd_apps(_args: argparse.Namespace) -> None:
    """Scan installed .desktop files for the visual App Picker."""
    dirs = [
        Path.home() / ".local/share/applications",
        Path.home() / ".local/share/flatpak/exports/share/applications",
        Path("/usr/local/share/applications"),
        Path("/usr/share/applications"),
        Path("/var/lib/flatpak/exports/share/applications"),
    ]
    seen: dict[str, dict] = {}
    for d in dirs:
        if not d.is_dir():
            continue
        for f in sorted(d.glob("*.desktop")):
            try:
                text = f.read_text(encoding="utf-8", errors="ignore")
            except Exception:
                continue
            in_main = False
            entry: dict[str, str] = {}
            for line in text.splitlines():
                s = line.strip()
                if not s or s.startswith("#"):
                    continue
                if s.startswith("["):
                    in_main = (s == "[Desktop Entry]")
                    continue
                if not in_main or "=" not in s:
                    continue
                k, v = s.split("=", 1)
                k = k.strip()
                if k in ("Type", "Name", "Exec", "Icon", "NoDisplay", "Hidden", "Terminal", "Categories", "GenericName"):
                    entry.setdefault(k, v.strip())
            if entry.get("Type") != "Application":
                continue
            if entry.get("NoDisplay", "").lower() == "true" or entry.get("Hidden", "").lower() == "true":
                continue
            name = entry.get("Name", "").strip()
            raw_exec = entry.get("Exec", "").strip()
            if not name or not raw_exec:
                continue
            clean_exec = _DESKTOP_FIELD_CODES_RE.sub("", raw_exec).replace("%%", "%").strip()
            if not clean_exec:
                continue
            key = name.lower()
            if key in seen:
                continue
            cats = [c for c in entry.get("Categories", "").split(";") if c]
            seen[key] = {
                "name": name,
                "exec": clean_exec,
                "icon": entry.get("Icon", ""),
                "category": cats[0] if cats else "App",
                "categories": cats,
                "desktopId": f.name,
                "terminal": entry.get("Terminal", "").lower() == "true",
            }
    apps = sorted(seen.values(), key=lambda a: a["name"].lower())
    by_desktop = {a["desktopId"].lower(): a for a in apps}

    def _mime_app(mime: str) -> dict | None:
        try:
            r = subprocess.run(["xdg-mime", "query", "default", mime], capture_output=True, text=True, timeout=2)
            did = r.stdout.strip().lower()
            if did and did in by_desktop:
                return by_desktop[did]
        except Exception:
            pass
        return None

    def _find_first(keywords: list[str], cat_fallback: str = "") -> dict | None:
        for kw in keywords:
            k = kw.lower()
            for a in apps:
                hay = f"{a['desktopId']} {a['name']} {a['exec']}".lower()
                if k in hay:
                    return a
        if cat_fallback:
            for a in apps:
                if cat_fallback in (a.get("categories") or []):
                    return a
        return None

    def _brief(a: dict | None) -> dict | None:
        if not a:
            return None
        return {
            "name": a["name"],
            "exec": a["exec"],
            "desktopId": a["desktopId"],
            "terminal": bool(a.get("terminal")),
        }

    term_env = os.environ.get("TERMINAL", "").strip()
    term_kws = ([term_env] if term_env else []) + ["kitty", "ghostty", "foot", "alacritty", "wezterm", "konsole", "gnome-terminal", "ptyxis"]
    detected_defaults = {
        "browser":  _brief(_mime_app("x-scheme-handler/https") or _find_first(["firefox", "zen", "brave", "chromium", "chrome", "vivaldi", "librewolf", "floorp"], "WebBrowser")),
        "files":    _brief(_mime_app("inode/directory") or _find_first(["nautilus", "dolphin", "thunar", "nemo", "pcmanfm", "cosmic-files"], "FileManager")),
        "notes":    _brief(_find_first(["obsidian", "logseq", "joplin", "standard-notes", "apostrophe", "vscodium", "code", "zed", "kate", "gnome-text-editor", "xed", "mousepad", "geany"])),
        "terminal": _brief(_find_first(term_kws, "TerminalEmulator")),
        "music":    _brief(_find_first(["spotify", "amberol", "elisa", "rhythmbox", "lollypop", "strawberry", "clementine", "gapless"])),
        "gaming":   _brief(_find_first(["steam", "heroic", "lutris", "prismlauncher", "bottles"])),
        "chat":     _brief(_find_first(["vesktop", "discord", "armcord", "webcord", "telegram", "element"])),
    }

    # Detect optional companion iNiR plugins actually installed on this machine
    installed_plugins = []
    for pname in ("inircalendar", "inirprint", "inirconnect"):
        if (Path.home() / ".local/share/inir/plugins" / pname).is_dir() or (Path.home() / ".config/quickshell/inir/modules" / pname).exists():
            installed_plugins.append(pname)

    # Strip internal categories list before emitting compact JSON
    clean_apps = [{k: v for k, v in a.items() if k != "categories"} for a in apps]
    emit({
        "ok": True,
        "apps": clean_apps,
        "detectedDefaults": detected_defaults,
        "installedPlugins": installed_plugins,
    })


BG_MEDIA_PID = DATA_DIR / "bg_media.pid"
ROUTINE_LOG = DATA_DIR / "last_routine.log"
_DEAD_YT_REDIRECTS = {
    "jfKfPfyJRdk": "https://www.youtube.com/@LofiGirl/live",
}


def _normalize_url(raw: str, for_mpv: bool = False) -> str:
    u = (raw or "").strip()
    if not u:
        return ""
    for dead_id, replacement in _DEAD_YT_REDIRECTS.items():
        if dead_id in u:
            u = replacement
            break
    # Plain search query without dot or scheme -> YouTube search (or ytsearch1: for mpv)
    if "://" not in u and "." not in u.split("/")[0]:
        if for_mpv:
            return f"ytsearch1:{u}"
        return f"https://www.youtube.com/results?search_query={urllib.parse.quote_plus(u)}"
    if not re.match(r"^[a-zA-Z][a-zA-Z0-9+.-]*://", u):
        u = "https://" + u
    # Upgrade http://youtube.com or http://youtu.be -> https://
    u = re.sub(r"^http://(www\.)?(youtube\.com|youtu\.be)/", r"https://www.\2/", u, flags=re.I)
    u = u.replace("https://www.youtu.be/", "https://youtu.be/")
    return u


def _resolve_default_browser_argv() -> list[str]:
    """Resolve the user's real default browser command directly from xdg-mime (avoids Niri X11 xdg-open stalls)."""
    try:
        r = subprocess.run(["xdg-mime", "query", "default", "x-scheme-handler/https"], capture_output=True, text=True, timeout=2)
        desktop_id = r.stdout.strip()
        if desktop_id:
            search_dirs = [
                Path.home() / ".local/share/applications",
                Path.home() / ".local/share/flatpak/exports/share/applications",
                Path("/usr/local/share/applications"),
                Path("/usr/share/applications"),
                Path("/var/lib/flatpak/exports/share/applications"),
            ]
            for d in search_dirs:
                f = d / desktop_id
                if not f.is_file():
                    continue
                in_main = False
                for line in f.read_text(encoding="utf-8", errors="ignore").splitlines():
                    s = line.strip()
                    if s.startswith("["):
                        in_main = (s == "[Desktop Entry]")
                        continue
                    if in_main and s.startswith("Exec="):
                        raw_exec = _DESKTOP_FIELD_CODES_RE.sub("", s.split("=", 1)[1]).strip()
                        if raw_exec:
                            parts = shlex.split(raw_exec)
                            if parts and shutil.which(parts[0]):
                                return parts
    except Exception:
        pass
    for cand in ("brave-origin", "brave", "firefox", "zen-browser", "chromium", "google-chrome-stable", "vivaldi-stable"):
        if shutil.which(cand):
            return [cand]
    return []


def _open_url_reliable(raw_url: str) -> tuple[bool, str]:
    url = _normalize_url(raw_url, for_mpv=False)
    if not url:
        return False, "Empty URL"
    browser = _resolve_default_browser_argv()
    if browser:
        subprocess.Popen(browser + [url], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        return True, f"{browser[0]} {url}"
    if shutil.which("gio"):
        subprocess.Popen(["gio", "open", url], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        return True, f"gio open {url}"
    if shutil.which("xdg-open"):
        subprocess.Popen(["xdg-open", url], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        return True, f"xdg-open {url}"
    return False, "No browser or URL opener found"


def _stop_bg_media() -> bool:
    stopped = False
    if BG_MEDIA_PID.is_file():
        try:
            pid = int(BG_MEDIA_PID.read_text(encoding="utf-8").strip())
            os.killpg(pid, signal.SIGTERM)
            stopped = True
        except Exception:
            try:
                pid = int(BG_MEDIA_PID.read_text(encoding="utf-8").strip())
                os.kill(pid, signal.SIGTERM)
                stopped = True
            except Exception:
                pass
        BG_MEDIA_PID.unlink(missing_ok=True)
    return stopped


def _bg_media_running() -> bool:
    if not BG_MEDIA_PID.is_file():
        return False
    try:
        pid = int(BG_MEDIA_PID.read_text(encoding="utf-8").strip())
        os.kill(pid, 0)
        return True
    except Exception:
        BG_MEDIA_PID.unlink(missing_ok=True)
        return False


def _play_media_url(raw_url: str, audio_only: bool = True) -> tuple[bool, str]:
    mpv = shutil.which("mpv")
    if not mpv:
        return _open_url_reliable(raw_url)
    target = _normalize_url(raw_url, for_mpv=True)
    if not target:
        return False, "Empty media URL"
    _stop_bg_media()
    argv = [mpv, "--really-quiet"]
    if audio_only:
        argv += ["--no-video", "--force-window=no", "--ytdl-format=bestaudio/best"]
    else:
        argv += ["--ytdl-format=bestvideo[height<=1080]+bestaudio/best"]
    argv.append(target)
    proc = subprocess.Popen(argv, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    BG_MEDIA_PID.write_text(str(proc.pid), encoding="utf-8")
    return True, f"mpv ({'audio' if audio_only else 'video'}) {target}"


def cmd_stop_bg_media(_args: argparse.Namespace) -> None:
    stopped = _stop_bg_media()
    emit({"ok": True, "stopped": stopped})


def _routine_actions(item: dict) -> list[dict]:
    acts = item.get("actions")
    if isinstance(acts, list) and len(acts) > 0:
        return [a for a in acts if isinstance(a, dict)]
    legacy = str(item.get("command", "")).strip()
    if legacy:
        return [{"type": "shell", "command": legacy}]
    return []


def _spawn_routine_runner(actions: list[dict], cfg: dict) -> None:
    """Spawn a detached subprocess running all routine steps in sequence (supports delays, media & TTS)."""
    payload = json.dumps({"actions": actions, "cfg": {
        "ttsEngine": cfg.get("ttsEngine", "auto"),
        "ttsSpeed": cfg.get("ttsSpeed", 1.0),
        "ttsVoice": cfg.get("ttsVoice", ""),
        "sttLanguage": cfg.get("sttLanguage", "auto"),
    }}, ensure_ascii=False)
    env = os.environ.copy()
    env["INIRVOICE_ROUTINE_JSON"] = payload
    subprocess.Popen(
        [sys.executable, "-B", str(Path(__file__).resolve()), "run-routine"],
        env=env,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )


def cmd_run_routine(_args: argparse.Namespace) -> None:
    """Internal detached runner for multi-step voice routines with step logging."""
    raw = os.environ.get("INIRVOICE_ROUTINE_JSON", "").strip()
    if not raw:
        return
    try:
        data = json.loads(raw)
    except Exception:
        return
    actions = data.get("actions") or []
    cfg = data.get("cfg") or {}
    logs: list[str] = []
    warnings: list[str] = []

    for idx, act in enumerate(actions, 1):
        if not isinstance(act, dict):
            continue
        t = str(act.get("type", "")).strip().lower()
        try:
            if t == "wait":
                secs = max(0.1, min(30.0, float(act.get("seconds", 1.0))))
                time.sleep(secs)
                logs.append(f"{idx}. wait {secs}s -> ok")
            elif t == "app":
                cmd = str(act.get("exec", "")).strip()
                if cmd:
                    parts = shlex.split(cmd)
                    bin_ok = bool(parts and (Path(parts[0]).is_file() or shutil.which(parts[0])))
                    if not bin_ok:
                        msg = f"App not found: {act.get('name') or parts[0]}"
                        warnings.append(msg)
                        logs.append(f"{idx}. app {cmd} -> {msg}")
                    elif act.get("terminal"):
                        term = shutil.which("kitty") or shutil.which("foot") or shutil.which("alacritty") or "kitty"
                        subprocess.Popen([term, "-e", "sh", "-c", cmd], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
                        logs.append(f"{idx}. app(term) {cmd} -> ok")
                    else:
                        subprocess.Popen(["sh", "-c", cmd], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
                        logs.append(f"{idx}. app {cmd} -> ok")
            elif t == "url":
                ok, info = _open_url_reliable(str(act.get("url", "")))
                logs.append(f"{idx}. url -> {info}")
                if not ok:
                    warnings.append(info)
            elif t == "media_audio":
                ok, info = _play_media_url(str(act.get("url", "")), audio_only=True)
                logs.append(f"{idx}. media_audio -> {info}")
                if not ok:
                    warnings.append(info)
            elif t == "media_video":
                ok, info = _play_media_url(str(act.get("url", "")), audio_only=False)
                logs.append(f"{idx}. media_video -> {info}")
                if not ok:
                    warnings.append(info)
            elif t == "shell_action":
                aid = str(act.get("actionId", "")).strip()
                spec = SHELL_ACTIONS.get(aid)
                if spec:
                    subprocess.run(spec[1], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False, timeout=8)
                    logs.append(f"{idx}. shell_action {aid} -> ok")
            elif t == "timer":
                mins = max(1, min(240, int(float(act.get("minutes", 25)))))
                subprocess.run(["inir", "timer", "countdown", str(mins * 60)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False, timeout=8)
                logs.append(f"{idx}. timer {mins}m -> ok")
            elif t == "volume":
                pct = max(0, min(150, int(float(act.get("percent", 50)))))
                subprocess.run(["wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", f"{pct}%"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False, timeout=5)
                logs.append(f"{idx}. volume {pct}% -> ok")
            elif t == "notify":
                title = str(act.get("title") or "iNiRVoice").strip()
                body = str(act.get("text") or "").strip()
                if shutil.which("notify-send"):
                    subprocess.Popen(["notify-send", "-a", "iNiRVoice", title, body], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
                logs.append(f"{idx}. notify -> ok")
            elif t == "speak":
                txt = str(act.get("text") or "").strip()
                if txt:
                    env = os.environ.copy()
                    env["INIRVOICE_TEXT"] = txt
                    subprocess.Popen(
                        [
                            sys.executable, "-B", str(Path(__file__).resolve()), "speak",
                            "--source", "stdin",
                            "--engine", str(cfg.get("ttsEngine", "auto")),
                            "--speed", str(cfg.get("ttsSpeed", 1.0)),
                            "--voice", str(cfg.get("ttsVoice", "")),
                            "--language", str(cfg.get("sttLanguage", "auto")),
                        ],
                        env=env,
                        stdout=subprocess.DEVNULL,
                        stderr=subprocess.DEVNULL,
                        start_new_session=True,
                    )
                    logs.append(f"{idx}. speak -> ok")
            elif t == "shell":
                cmd = str(act.get("command", "")).strip()
                if cmd:
                    subprocess.Popen(["sh", "-c", cmd], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
                    logs.append(f"{idx}. shell -> ok")
        except Exception as exc:
            logs.append(f"{idx}. {t} -> error: {exc}")
            warnings.append(f"{t}: {exc}")
        time.sleep(0.14)

    try:
        DATA_DIR.mkdir(parents=True, exist_ok=True)
        ROUTINE_LOG.write_text("\n".join(logs) + "\n", encoding="utf-8")
    except Exception:
        pass
    if warnings and shutil.which("notify-send"):
        subprocess.Popen(["notify-send", "-a", "iNiRVoice", "Routine warning", " · ".join(warnings[:2])], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)


def _phrase_matches(trigger: str, norm_spoken: str, spoken_words: set[str]) -> bool:
    t = _norm(trigger)
    if not t:
        return False
    if t in norm_spoken:
        return True
    t_words = [w for w in t.split() if len(w) > 1]
    if len(t_words) >= 2 and all(w in spoken_words for w in t_words):
        return True
    return False


def cmd_command(args: argparse.Namespace) -> None:
    cfg: dict = {}
    custom_list: list = []
    if CONFIG_PATH.is_file():
        try:
            cfg = json.loads(CONFIG_PATH.read_text(encoding="utf-8"))
            custom_list = cfg.get("customCommands", []) or []
        except Exception:
            pass

    # Direct execution of an unsaved draft (from Routine Editor ▶ Test Draft button)
    if getattr(args, "test_draft", False):
        draft_raw = os.environ.get("INIRVOICE_DRAFT_ACTIONS", "").strip()
        try:
            acts = json.loads(draft_raw)
        except Exception:
            acts = []
        if isinstance(acts, list) and acts:
            _spawn_routine_runner(acts, cfg)
            emit({"ok": True, "matched": True, "label": "Routine Test", "steps": len(acts), "spoken": "Test"})
            return
        emit({"ok": False, "matched": False, "error": "No actions to test"})
        return

    # Direct execution by routine ID (from UI ▶ Run button)
    rid = str(getattr(args, "routine_id", "") or "").strip()
    if rid:
        for item in custom_list:
            if isinstance(item, dict) and str(item.get("id", "")) == rid:
                acts = _routine_actions(item)
                if acts:
                    _spawn_routine_runner(acts, cfg)
                    lbl = str(item.get("name") or item.get("phrase") or rid)
                    emit({"ok": True, "matched": True, "label": lbl, "steps": len(acts), "spoken": str(item.get("phrase") or lbl)})
                    return
        emit({"ok": False, "matched": False, "error": "Routine not found"})
        return

    raw_text = (os.environ.get("INIRVOICE_TEXT", "") or (sys.stdin.read() if args.stdin else (args.text or ""))).strip()
    norm_text = _norm(raw_text)
    if not norm_text:
        emit({"ok": False, "matched": False, "error": "Empty command"})
        return
    spoken_words = set(norm_text.split())

    # 1. Check user custom commands & multi-step routines from config
    for item in custom_list:
        if not isinstance(item, dict):
            continue
        if item.get("enabled") is False:
            continue
        acts = _routine_actions(item)
        if not acts:
            continue
        triggers = [str(item.get("phrase", ""))]
        aliases_raw = item.get("aliases", "")
        if isinstance(aliases_raw, str) and aliases_raw.strip():
            triggers.extend(p.strip() for p in aliases_raw.split(",") if p.strip())
        elif isinstance(aliases_raw, list):
            triggers.extend(str(p).strip() for p in aliases_raw if str(p).strip())
        if any(_phrase_matches(tr, norm_text, spoken_words) for tr in triggers):
            _spawn_routine_runner(acts, cfg)
            lbl = str(item.get("name") or item.get("phrase") or "Routine")
            emit({"ok": True, "matched": True, "label": lbl, "steps": len(acts), "spoken": raw_text})
            return

    # 2. Check built-in ES/EN & multilingual exact/substring triggers
    for triggers, label, argv in BUILTIN_COMMANDS:
        for trig in triggers:
            if trig in norm_text:
                subprocess.Popen(argv, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
                emit({"ok": True, "matched": True, "label": label, "action": " ".join(argv), "spoken": raw_text})
                return

    # 3. Smart natural-language keyword matching (handles articles/filler like "sube EL volumen", "cambia A LA familia ansi")
    words = set(norm_text.split())
    def has_any(*opts: str) -> bool:
        return any(o in words or o in norm_text for o in opts)

    fuzzy_rules: list[tuple[bool, str, list[str]]] = [
        (has_any("ansi") and has_any("cambia", "pon", "modo", "switch", "familia", "family", "tema"), "Family → ANSi", ["inir", "panelFamily", "set", "ansi"]),
        (has_any("iris") and has_any("cambia", "pon", "modo", "switch", "familia", "family", "tema"), "Family → iRiS", ["inir", "panelFamily", "set", "iris"]),
        (has_any("waffle", "wafl") and has_any("cambia", "pon", "modo", "switch", "familia", "family", "tema"), "Family → Waffle", ["inir", "panelFamily", "set", "waffle"]),
        (has_any("nihil", "nil") and has_any("cambia", "pon", "modo", "switch", "familia", "family", "tema"), "Family → NiHiL", ["inir", "panelFamily", "set", "nihil"]),
        (has_any("material") and has_any("cambia", "pon", "modo", "switch", "familia", "family", "tema"), "Family → Material", ["inir", "panelFamily", "set", "ii"]),
        (has_any("familia", "family", "tema") and has_any("siguiente", "next", "otra", "otro", "cambia", "cycle"), "Cycle family", ["inir", "panelFamily", "cycle"]),
        (has_any("volumen", "volume", "sonido", "audio") and has_any("sube", "subir", "mas", "arriba", "up", "raise", "increase", "louder", "aumenta", "alza", "monte"), "Volume +10%", ["wpctl", "set-volume", "-l", "1.5", "@DEFAULT_AUDIO_SINK@", "10%+"]),
        (has_any("volumen", "volume", "sonido", "audio") and has_any("baja", "bajar", "menos", "abajo", "down", "lower", "decrease", "quieter", "abaixa", "baisse"), "Volume -10%", ["wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", "10%-"]),
        (has_any("silencia", "silenciar", "mute", "mutear", "calla", "stumm", "muet"), "Toggle mute", ["wpctl", "set-mute", "@DEFAULT_AUDIO_SINK@", "toggle"]),
        (has_any("pausa", "pausar", "pause", "reproduce", "reproducir", "play") and not has_any("siguiente", "anterior", "next", "previous"), "Media Play/Pause", ["inir", "mpris", "playPause"]),
        (has_any("siguiente", "next", "skip", "salta") and has_any("cancion", "musica", "track", "song", "pista", "video"), "Next track", ["inir", "mpris", "next"]),
        (has_any("anterior", "previous", "prev", "regresa") and has_any("cancion", "musica", "track", "song", "pista"), "Previous track", ["inir", "mpris", "previous"]),
        (has_any("izquierdo", "izquierda", "left") and has_any("panel", "barra", "sidebar", "abre", "cierra", "open"), "Toggle Left Sidebar", ["inir", "sidebarLeft", "toggle"]),
        (has_any("derecho", "derecha", "right") and has_any("panel", "barra", "sidebar", "abre", "cierra", "open"), "Toggle Right Sidebar", ["inir", "sidebarRight", "toggle"]),
        (has_any("overview", "vista", "ventanas", "escritorio", "apercu", "ubersicht"), "Toggle Overview", ["inir", "overview", "toggle"]),
        (has_any("captura", "screenshot", "pantallazo", "foto", "snip"), "Screenshot", ["inir", "region", "screenshot"]),
        (has_any("bloquea", "bloquear", "lock") and has_any("pantalla", "screen", "pc", "sesion", "session"), "Lock screen", ["inir", "lock", "activate"]),
        (has_any("terminal", "kitty", "consola") and has_any("abre", "abrir", "open", "lanza", "launch"), "Launch terminal", ["inir", "terminal"]),
        (has_any("archivos", "files", "nautilus", "carpetas") and has_any("abre", "abrir", "open"), "Launch Files", ["gio", "open", str(Path.home())]),
        (has_any("navegador", "browser", "firefox", "brave", "chrome") and has_any("abre", "abrir", "open"), "Launch browser", ["inir", "browser"]),
        (has_any("calendario", "calendar") and has_any("abre", "abrir", "open", "cierra", "toggle"), "Toggle iNiRCalendar", ["inir", "inircalendar", "toggle"]),
        (has_any("impresora", "printer", "print") and has_any("abre", "abrir", "open", "cierra", "toggle"), "Toggle iNiRPrint", ["inir", "inirprint", "toggle"]),
        (has_any("telefono", "celular", "phone", "connect") and has_any("abre", "abrir", "open", "cierra", "toggle"), "Toggle iNiRConnect", ["inir", "inirconnect", "toggle"]),
        (has_any("notificaciones", "notifications", "molestar", "disturb", "dnd") and has_any("silencia", "silenciar", "no", "silence", "mute", "oculta", "apaga"), "Toggle Do Not Disturb", ["inir", "notifications", "toggleSilent"]),
        (has_any("notificaciones", "notifications") and has_any("limpia", "limpiar", "borra", "borrar", "clear"), "Clear notifications", ["inir", "notifications", "clearAll"]),
        (has_any("pomodoro"), "Toggle Pomodoro", ["inir", "timer", "pomodoro"]),
        (has_any("oscuro", "dark") and has_any("modo", "tema", "mode", "theme", "pon", "cambia"), "Dark mode", ["inir", "color-mode", "set", "dark"]),
        (has_any("claro", "light") and has_any("modo", "tema", "mode", "theme", "pon", "cambia"), "Light mode", ["inir", "color-mode", "set", "light"]),
        (has_any("juego", "gaming", "gamemode") and has_any("modo", "mode", "activa", "pon", "toggle"), "Toggle Game Mode", ["inir", "gamemode", "toggle"]),
    ]
    for matched, label, argv in fuzzy_rules:
        if matched:
            subprocess.Popen(argv, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
            emit({"ok": True, "matched": True, "label": label, "action": " ".join(argv), "spoken": raw_text})
            return

    emit({"ok": True, "matched": False, "spoken": raw_text})


def cmd_speak(args: argparse.Namespace) -> None:
    source = (args.source or "stdin").lower()
    if source == "clipboard":
        r = subprocess.run(["wl-paste", "--no-newline"], capture_output=True, text=True) if shutil.which("wl-paste") else None
        text = r.stdout.strip() if r and r.returncode == 0 else ""
    elif source == "selection":
        r = subprocess.run(["wl-paste", "--primary", "--no-newline"], capture_output=True, text=True) if shutil.which("wl-paste") else None
        text = r.stdout.strip() if r and r.returncode == 0 else ""
    else:
        text = (os.environ.get("INIRVOICE_TEXT", "") or sys.stdin.read()).strip()

    if not text:
        emit({"type": "error", "error": "Nothing to read aloud"})
        return

    engine = (args.engine or "auto").lower()
    speed = max(0.6, min(2.0, float(args.speed or 1.0)))
    voice = (args.voice or "").strip()
    raw_lang = (args.language or "auto").strip()
    if not raw_lang or raw_lang == "auto":
        raw_lang = os.environ.get("LC_ALL") or os.environ.get("LANG") or "en"
    lang = raw_lang.split("_")[0].split("-")[0].lower()

    piper_bin = shutil.which("piper") or shutil.which("piper-tts") or ""
    piper_voices = find_piper_voices()
    edge_bin = find_edge_tts_bin()
    espeak_bin = shutil.which("espeak-ng") or shutil.which("espeak") or ""

    if engine == "auto":
        if piper_bin and piper_voices:
            engine = "piper"
        elif edge_bin:
            engine = "edge"
        elif espeak_bin:
            engine = "espeak"
        else:
            emit({"type": "error", "error": "No TTS engine installed (install piper-tts, edge-tts or espeak-ng)"})
            return

    emit({"type": "speaking", "engine": engine, "text": text[:160]})

    tmp_audio = Path(tempfile.gettempdir()) / f"inirvoice-tts-{uuid.uuid4().hex[:8]}"
    player_cmd = None
    if shutil.which("ffplay"):
        player_cmd = lambda p: ["ffplay", "-nodisp", "-autoexit", "-loglevel", "quiet", str(p)]
    elif shutil.which("pw-play"):
        player_cmd = lambda p: ["pw-play", str(p)]
    elif shutil.which("paplay"):
        player_cmd = lambda p: ["paplay", str(p)]

    try:
        if engine == "piper":
            if not (piper_bin and piper_voices):
                emit({"type": "error", "error": "Piper binary or .onnx voice model not found"})
                return
            model_path = piper_voices[0]["path"]
            for v in piper_voices:
                if voice and voice in (v["name"], v["path"]):
                    model_path = v["path"]
                    break
            wav_file = tmp_audio.with_suffix(".wav")
            length_scale = str(round(1.0 / speed, 2))
            p1 = subprocess.run(
                [piper_bin, "--model", model_path, "--length_scale", length_scale, "--output_file", str(wav_file)],
                input=text.encode("utf-8"),
                capture_output=True,
            )
            if p1.returncode != 0 or not wav_file.is_file():
                emit({"type": "error", "error": (p1.stderr.decode("utf-8", "replace") or "piper failed")[:220]})
                return
            if player_cmd:
                subprocess.run(player_cmd(wav_file), check=False)
            wav_file.unlink(missing_ok=True)
        elif engine == "edge":
            if not edge_bin:
                emit({"type": "error", "error": "edge-tts not installed"})
                return
            mp3_file = tmp_audio.with_suffix(".mp3")
            default_voice = "es-MX-DaliaNeural" if lang == "es" else "en-US-AriaNeural"
            rate_pct = int(round((speed - 1.0) * 100))
            rate_arg = f"{rate_pct:+d}%"
            p1 = subprocess.run(
                [edge_bin, "--voice", voice or default_voice, f"--rate={rate_arg}", "--text", text, "--write-media", str(mp3_file)],
                capture_output=True,
                text=True,
            )
            if p1.returncode != 0 or not mp3_file.is_file():
                emit({"type": "error", "error": (p1.stderr or "edge-tts failed")[:220]})
                return
            if player_cmd:
                subprocess.run(player_cmd(mp3_file), check=False)
            mp3_file.unlink(missing_ok=True)
        elif engine == "espeak":
            if not espeak_bin:
                emit({"type": "error", "error": "espeak-ng not installed"})
                return
            wpm = str(int(round(165 * speed)))
            es_voice = voice or ("es-419" if lang == "es" else "en")
            subprocess.run([espeak_bin, "-v", es_voice, "-s", wpm, text], check=False)
        else:
            emit({"type": "error", "error": f"Unknown TTS engine: {engine}"})
            return
        emit({"type": "done"})
    except Exception as e:
        emit({"type": "error", "error": str(e)})


def main() -> None:
    parser = argparse.ArgumentParser(prog="voice_backend.py")
    sub = parser.add_subparsers(dest="cmd", required=True)

    sub.add_parser("probe")

    p_rec = sub.add_parser("record")
    p_rec.add_argument("--out", default="")
    p_rec.add_argument("--max-sec", default="120")
    p_rec.add_argument("--source", default="auto")
    p_rec.add_argument("--auto-stop-silence", default="0")

    p_tr = sub.add_parser("transcribe")
    p_tr.add_argument("--audio", required=True)
    p_tr.add_argument("--provider", default="auto")
    p_tr.add_argument("--language", default="auto")
    p_tr.add_argument("--model", default="")

    p_inj = sub.add_parser("inject")
    p_inj.add_argument("--mode", default="type")

    p_dl = sub.add_parser("download-model")
    p_dl.add_argument("--name", required=True)

    p_dm = sub.add_parser("delete-model")
    p_dm.add_argument("--name", required=True)

    sub.add_parser("setup-runtime")
    sub.add_parser("apps")
    sub.add_parser("run-routine")
    sub.add_parser("stop-bg-media")

    p_mem = sub.add_parser("memos")
    p_mem.add_argument("action", choices=["list", "save", "delete", "rename", "toggle-pin", "set-tag", "update-transcript", "export", "open-exports"])
    p_mem.add_argument("--id", default="")
    p_mem.add_argument("--audio", default="")
    p_mem.add_argument("--title", default="")
    p_mem.add_argument("--tag", default="")
    p_mem.add_argument("--format", default="ogg")
    p_mem.add_argument("--duration", default="0")
    p_mem.add_argument("--transcript", default="")
    p_mem.add_argument("--waveform", default="[]")
    p_mem.add_argument("--stdin", action="store_true")

    p_cmd = sub.add_parser("command")
    p_cmd.add_argument("--text", default="")
    p_cmd.add_argument("--routine-id", default="")
    p_cmd.add_argument("--test-draft", action="store_true")
    p_cmd.add_argument("--stdin", action="store_true")

    p_spk = sub.add_parser("speak")
    p_spk.add_argument("--source", default="stdin")
    p_spk.add_argument("--engine", default="auto")
    p_spk.add_argument("--speed", default="1.0")
    p_spk.add_argument("--voice", default="")
    p_spk.add_argument("--language", default="auto")

    args = parser.parse_args()
    dispatch = {
        "probe": cmd_probe,
        "record": cmd_record,
        "transcribe": cmd_transcribe,
        "inject": cmd_inject,
        "download-model": cmd_download_model,
        "delete-model": cmd_delete_model,
        "setup-runtime": cmd_setup_runtime,
        "apps": cmd_apps,
        "run-routine": cmd_run_routine,
        "stop-bg-media": cmd_stop_bg_media,
        "memos": cmd_memos,
        "command": cmd_command,
        "speak": cmd_speak,
    }
    dispatch[args.cmd](args)


if __name__ == "__main__":
    main()
