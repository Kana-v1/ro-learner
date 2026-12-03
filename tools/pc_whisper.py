"""
Whisper on the PC for recorded answers: the same model as the app
(large-v3 2024-09-30) but uncompressed, which on 12B-13F heard about half as
many answers again right as the phone's 626 MB copy. ingest_results.py runs
it on the misses' recordings, so a miss the phone misheard isn't kept as a
struggle.

Runs in its own environment, .venv-whisper (faster-whisper + CUDA libraries),
so the rest of the tools keep needing nothing but python3:

    python3 -m venv .venv-whisper
    .venv-whisper/bin/pip install faster-whisper nvidia-cublas-cu12 "nvidia-cudnn-cu12==9.*"

Reads [{"audio": path, "prompt": text}, ...] as JSON on stdin and writes the
transcripts, in the same order, as a JSON list on stdout. Uses the GPU when
it can, else the CPU (slower, same results within a word or two).
"""
import json
import subprocess
import sys

import numpy as np
from faster_whisper import WhisperModel


def samples(path):
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-f", "f32le", "-ac", "1", "-ar", "16000", "-"],
                         capture_output=True, check=True).stdout
    return np.frombuffer(raw, np.float32).copy()


def model():
    try:
        return WhisperModel("large-v3-turbo", device="cuda", compute_type="float16")
    except Exception as e:       # no GPU, or its libraries didn't load
        print(f"pc_whisper: no GPU ({e}); using the CPU", file=sys.stderr)
        return WhisperModel("large-v3-turbo", device="cpu", compute_type="int8")


def main():
    jobs = json.load(sys.stdin)
    m = model()
    out = []
    for job in jobs:
        # As WhisperEngine.swift asks it: Romanian, the expected answer (and
        # its accepted phrasings) as the prompt, greedy with two fallbacks.
        segs, _ = m.transcribe(samples(job["audio"]), language="ro", beam_size=1,
                               temperature=[0.0, 0.2, 0.4], without_timestamps=True,
                               initial_prompt=job["prompt"], condition_on_previous_text=False)
        out.append(" ".join(s.text for s in segs).strip())
        print(f"  {len(out)}/{len(jobs)}", end="\r", file=sys.stderr, flush=True)
    json.dump(out, sys.stdout, ensure_ascii=False)


if __name__ == "__main__":
    main()
