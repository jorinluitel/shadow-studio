# Shadow Studio song splitter: one mixed song in, a vocal stem and a backing
# track out, using Demucs (MIT licence, https://github.com/adefossez/demucs).
# It runs as a separate program; the app starts it once per song.
#
# Usage (run with the helper's venv):
#   separate.py --download                  fetch the model, then exit
#   separate.py --selftest                  split a short generated mix, then exit
#   separate.py <song.wav> <vocal.wav> <backing.wav>
#
# The input is a 44.1 kHz WAV (the app converts other formats first). While it
# works it prints "PROGRESS <0..1>" lines; at the end one JSON line:
#   {"ok": true, "seconds": 49.3, "device": "cpu"}  or  {"ok": false, "error": "..."}
# Logs go to stderr.
import json
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
# Models are kept next to this script, not in ~/.cache.
os.environ.setdefault("TORCH_HOME", os.path.join(HERE, "models"))

import numpy as np  # noqa: E402
import soundfile as sf  # noqa: E402
import torch  # noqa: E402

import demucs.apply as dapply  # noqa: E402
from demucs.pretrained import get_model  # noqa: E402

MODEL = "htdemucs"
RATE = 44100


def log(*a):
    print(*a, file=sys.stderr, flush=True)


def say(line):
    print(line, flush=True)


class _Progress:
    """Stands in for tqdm inside demucs.apply: prints PROGRESS lines."""

    @staticmethod
    def tqdm(iterable, **_):
        items = list(iterable)
        for i, item in enumerate(items):
            yield item
            say(f"PROGRESS {(i + 1) / max(1, len(items)):.3f}")


def device():
    # The Apple GPU can't run htdemucs (a convolution with over 65,536 output
    # channels fails on MPS), and the CPU splits a 3-minute song in about a
    # minute, so the CPU is used.
    return "cpu"


def load_model():
    t0 = time.time()
    model = get_model(MODEL)
    model.eval()
    log(f"model {MODEL} loaded in {time.time() - t0:.1f}s")
    return model


@torch.no_grad()
def split(model, wav, dev):
    """wav: (channels, samples) float32 at RATE. Returns (vocal, backing)."""
    if wav.shape[0] == 1:
        wav = np.repeat(wav, 2, axis=0)
    wav = wav[:2]
    x = torch.from_numpy(np.ascontiguousarray(wav)).float()
    ref = x.mean(0)
    mean, std = ref.mean(), ref.std().clamp_min(1e-8)
    x = (x - mean) / std
    dapply.tqdm = _Progress
    out = dapply.apply_model(model, x[None], device=dev, shifts=1, split=True, overlap=0.25, progress=True)[0]
    out = out * std + mean
    names = list(model.sources)
    vocal = out[names.index("vocals")]
    backing = sum(out[i] for i, n in enumerate(names) if n != "vocals")
    return vocal.cpu().numpy(), backing.cpu().numpy()


def write(path, x):
    peak = float(np.max(np.abs(x))) if x.size else 0.0
    if peak > 0.999:
        x = x * (0.999 / peak)
    tmp = path + ".part.wav"
    sf.write(tmp, x.T, RATE, subtype="PCM_24")
    os.replace(tmp, path)


def run(src, vocal_out, backing_out):
    t0 = time.time()
    wav, rate = sf.read(src, dtype="float32", always_2d=True)
    if rate != RATE:
        raise ValueError(f"expected {RATE} Hz, got {rate}")
    model = load_model()
    dev = device()
    vocal, backing = split(model, wav.T, dev)
    write(vocal_out, vocal)
    write(backing_out, backing)
    return time.time() - t0, dev


def selftest():
    import tempfile
    t = np.arange(4 * RATE) / RATE
    voice = 0.3 * np.sin(2 * np.pi * (220 + 20 * np.sin(2 * np.pi * 5 * t)) * t)
    music = 0.2 * np.sign(np.sin(2 * np.pi * 110 * t))
    d = tempfile.mkdtemp()
    src, v, b = (os.path.join(d, n) for n in ("mix.wav", "v.wav", "b.wav"))
    sf.write(src, np.stack([voice + music] * 2).T, RATE)
    secs, dev = run(src, v, b)
    assert sf.info(v).frames == 4 * RATE and sf.info(b).frames == 4 * RATE
    log(f"selftest ok in {secs:.1f}s on {dev}")


def main():
    if "--download" in sys.argv:
        load_model()
        return
    if "--selftest" in sys.argv:
        selftest()
        return
    if len(sys.argv) != 4:
        say(json.dumps({"ok": False, "error": "usage: separate.py song.wav vocal.wav backing.wav"}))
        sys.exit(2)
    try:
        secs, dev = run(*sys.argv[1:4])
        say(json.dumps({"ok": True, "seconds": round(secs, 1), "device": dev}))
    except Exception as e:  # report, don't crash silently
        import traceback
        traceback.print_exc(file=sys.stderr)
        say(json.dumps({"ok": False, "error": f"{type(e).__name__}: {e}"}))
        sys.exit(1)


if __name__ == "__main__":
    main()
