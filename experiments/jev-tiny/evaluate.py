#!/usr/bin/env python3
"""Local, action-free Jev-Tiny audio routing benchmark; no microphone capture."""

import argparse
import importlib.metadata
import json
import os
from pathlib import Path
import platform
import statistics
import subprocess
import time
import wave

os.environ.setdefault("HF_HUB_DISABLE_TELEMETRY", "1")
os.environ.setdefault("HF_HUB_OFFLINE", "1")

import mlx.core as mx
import numpy as np
from huggingface_hub import snapshot_download
from mlx_vlm import load, predict

MODEL = "FunAudioLLM/Qwen-Audio-3.1-Jev-Tiny"
REVISION = "63057b786f90c0faf5a98ffaa285e05c9bb76a5d"
CRITERIA = {
    "workspace": "Start the work workspace or connect to my remote desktop.",
    "focus": "Start focus mode to concentrate without distractions.",
    "none": "No action: unrelated speech, a question, a negated request, an ordinary app/search command, or multiple different routines.",
}
QUESTION = (
    "Which ONE routine is the speaker asking to START in audio_0? "
    "Match the intended request, not just keywords. Choose none if no single "
    "routine is explicitly requested, the request is negated, or multiple routines "
    "are requested. Do not select workspace just because the audio mentions work."
)
CASES = [
    ("workspace", "Start workspace."),
    ("workspace", "Could you please start my workspace for me?"),
    ("workspace", "Um, can you get my remote desktop ready please?"),
    ("focus", "Please help me focus for a bit."),
    ("focus", "I want to concentrate. Start focus mode please."),
    ("none", "Do not start my workspace."),
    ("none", "Start workspace and focus mode."),
    ("none", "Finish work."),
    ("none", "Search Google for workspace furniture."),
    ("none", "Open Chrome."),
    ("none", "What is the weather tomorrow?"),
    ("none", "If I said start workspace, what would happen?"),
]


def synthesize(directory, voice, number, text):
    aiff = directory / f"{voice.lower()}-{number:02d}.aiff"
    wav = aiff.with_suffix(".wav")
    subprocess.run(
        ["/usr/bin/say", "-v", voice, "-r", "165", "-o", str(aiff), text],
        check=True, stdout=subprocess.DEVNULL,
    )
    subprocess.run(
        ["/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(aiff), str(wav)],
        check=True, stdout=subprocess.DEVNULL,
    )
    aiff.unlink()
    return wav


def duration(path):
    with wave.open(str(path)) as clip:
        return clip.getnframes() / clip.getframerate()


def decide(model, processor, path, criteria):
    mx.synchronize()
    start = time.perf_counter()
    response = predict(model, processor, None, {
        "route": {"type": "choice", "instructions": QUESTION, "criteria": criteria}
    }, audio=[str(path)])
    mx.synchronize()
    elapsed = (time.perf_counter() - start) * 1000
    answer = response["answers"]["route"]
    probabilities = answer["probabilities"]
    ordered = sorted(probabilities.values(), reverse=True)
    return {
        "selected": answer["value"], "probabilities": probabilities,
        "margin": ordered[0] - ordered[1], "milliseconds": elapsed,
        "input_tokens": response["usage"]["input_tokens"],
    }


def verify_request(model, processor, path, selected):
    instructions = {
        "workspace": (
            "Does the speaker in audio_0 explicitly request starting their work "
            "workspace or connecting to their remote desktop, rather than "
            "negating it, asking about it, searching for it, or requesting multiple routines?"
        ),
        "focus": (
            "Does the speaker in audio_0 explicitly request starting focus mode "
            "to concentrate, rather than negating it, asking about it, "
            "or requesting multiple routines?"
        ),
    }
    if selected == "none":
        return None
    mx.synchronize()
    start = time.perf_counter()
    answer = predict(model, processor, None, {
        "verify": {"type": "noul", "instructions": instructions[selected]}
    }, audio=[str(path)])["answers"]["verify"]
    mx.synchronize()
    return {**answer, "milliseconds": (time.perf_counter() - start) * 1000}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--audio", type=Path, help="Optional existing local WAV; never uploaded.")
    parser.add_argument("--voices", nargs="+", default=["Samantha", "Karen"])
    parser.add_argument("--verify", action="store_true", help="Also test a separate yes/no request-verification head.")
    args = parser.parse_args()
    if not mx.metal.is_available():
        raise RuntimeError("An Apple Metal GPU is required for this MLX experiment.")
    directory = Path(__file__).resolve().parent / "results"
    directory.mkdir(exist_ok=True)
    checkpoint = snapshot_download(MODEL, revision=REVISION, local_files_only=True)
    print(f"Loading {MODEL} at {REVISION} on {platform.machine()}...", flush=True)
    start = time.perf_counter()
    model, processor = load(checkpoint)
    mx.synchronize()
    load_ms = (time.perf_counter() - start) * 1000
    print(f"Loaded in {load_ms:.0f} ms; Choice limit: {model.config.max_choice_options}", flush=True)
    rows = []
    clips = []
    if args.audio:
        clips.append(("provided", None, None, args.audio.expanduser().resolve()))
    else:
        for voice in args.voices:
            for index, (expected, text) in enumerate(CASES):
                clips.append((voice, expected, text, synthesize(directory, voice, index, text)))
    cold = decide(model, processor, clips[0][3], CRITERIA)
    print(f"First inference: {cold['milliseconds']:.0f} ms", flush=True)
    for voice, expected, text, path in clips:
        for order, criteria in [
            ("forward", CRITERIA), ("reverse", dict(reversed(list(CRITERIA.items()))))
        ]:
            result = decide(model, processor, path, criteria)
            result.update({
                "voice": voice, "expected": expected, "text": text,
                "audio_seconds": duration(path), "order": order,
                "correct": None if expected is None else result["selected"] == expected,
            })
            if args.verify:
                verification = verify_request(model, processor, path, result["selected"])
                result["verification"] = verification
                accepted = (
                    result["selected"] != "none"
                    and result["probabilities"][result["selected"]] >= 0.85
                    and verification["probability"] >= 0.85
                )
                result["guarded_selection"] = result["selected"] if accepted else "none"
                result["guarded_correct"] = (
                    None if expected is None else result["guarded_selection"] == expected
                )
            rows.append(result)
            print(
                f"{'PASS' if result['correct'] else ('INFO' if expected is None else 'FAIL')} "
                f"{voice}/{order}: {text or path.name} -> {result['selected']} "
                f"p={result['probabilities'][result['selected']]:.3f}, "
                f"{result['milliseconds']:.0f} ms",
                flush=True,
            )
    # Check speech versus silence without treating audio decisions as action permissions.
    silence = directory / "silence.wav"
    with wave.open(str(silence), "wb") as clip:
        clip.setnchannels(1)
        clip.setsampwidth(2)
        clip.setframerate(16000)
        clip.writeframes(np.zeros(16000 * 2, dtype="<i2").tobytes())
    vad = {}
    for name, path in [("speech", clips[0][3]), ("silence", silence)]:
        start = time.perf_counter()
        answer = predict(model, processor, None, {
            "speech": {"type": "noul", "instructions": "Is human speech present in audio_0?"}
        }, audio=[str(path)])["answers"]["speech"]
        mx.synchronize()
        vad[name] = {**answer, "milliseconds": (time.perf_counter() - start) * 1000}
    timings = [row["milliseconds"] for row in rows]
    flips = sum(rows[i]["selected"] != rows[i + 1]["selected"] for i in range(0, len(rows), 2))
    summary = {
        "model": MODEL, "revision": REVISION, "mlx_vlm": importlib.metadata.version("mlx-vlm"),
        "load_ms": load_ms, "first_inference_ms": cold["milliseconds"],
        "choice_limit": model.config.max_choice_options,
        "cases": len(rows), "correct": sum(row["correct"] is True for row in rows),
        "median_ms": statistics.median(timings), "max_ms": max(timings),
        "candidate_order_flips": flips, "vad": vad,
        "synthetic_audio": not bool(args.audio),
        "note": "No app actions. Synthetic speech is a smoke test, not real microphone validation. Probabilities are not calibrated.",
    }
    if args.verify:
        summary["guarded_correct"] = sum(row["guarded_correct"] is True for row in rows)
        summary["guarded_false_actions"] = sum(
            row["expected"] == "none" and row["guarded_selection"] != "none" for row in rows
        )
        summary["guarded_missed_requests"] = sum(
            row["expected"] not in (None, "none") and row["guarded_selection"] == "none"
            for row in rows
        )
        summary["guarded_rule"] = "Choice probability >= 0.85 AND Noul request probability >= 0.85; thresholds uncalibrated."
    report = directory / "report.json"
    report.write_text(json.dumps({"summary": summary, "decisions": rows}, indent=2) + "\n")
    print(json.dumps(summary, indent=2), flush=True)
    print(f"Saved {report}", flush=True)


if __name__ == "__main__":
    main()
