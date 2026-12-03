# Shadow Studio "Reference in my voice" helper.
#
# Copyright (C) 2026 Shadow Studio contributors.
# This file uses Seed-VC (https://github.com/Plachtaa/seed-vc) and is
# therefore licensed under the GNU General Public License v3.0 (or later),
# unlike the rest of Shadow Studio. It runs as a separate program; the app
# talks to it over stdin/stdout only.
#
# The conversion follows Seed-VC's inference.py (f0-conditioned 44.1 kHz
# model): the reference phrase keeps its words, timing and melody, and takes
# the voice of the sample.
#
# Usage (run with the helper's venv, from any folder):
#   server.py --download     fetch the model files, then exit
#   server.py --selftest     convert a short generated tone sweep, then exit
#   server.py                serve: one JSON request per stdin line, one JSON
#                            reply per stdout line. Logs go to stderr.
#
# Request:  {"id": 1, "source": "ref.wav", "voice": "me.wav", "out": "x.wav",
#            "mode": "speech" | "singing", "semitones": 0, "steps": 30}
# Reply:    {"id": 1, "ok": true, "seconds": 3.2, "duration": 5.1}
#           {"id": 1, "ok": false, "error": "..."}
import json
import os
import sys
import time
import types

# Some layers (the vocoder) have no Apple-GPU version; run those on the CPU.
os.environ.setdefault("PYTORCH_ENABLE_MPS_FALLBACK", "1")
os.environ.setdefault("TOKENIZERS_PARALLELISM", "false")

HERE = os.path.dirname(os.path.abspath(__file__))
SEEDVC = os.path.join(HERE, "seed-vc")


def log(*a):
    print(*a, file=sys.stderr, flush=True)


# Seed-VC resolves its configs and model cache relative to its own folder.
os.chdir(SEEDVC)
sys.path.insert(0, SEEDVC)
_real_stdout = sys.stdout
sys.stdout = sys.stderr  # Seed-VC prints while loading; keep stdout for replies.

import numpy as np  # noqa: E402
import torch  # noqa: E402
import torchaudio  # noqa: E402
import librosa  # noqa: E402

import inference as seed  # noqa: E402  (sets the model cache to ./checkpoints)

MODELS = None


def vocode(vocoder_fn, mel, hop=512, piece=88, pad=16):
    # The Apple-GPU version of BigVGAN's upsampling fails past 65,536 output
    # samples (128 frames), so the mel is vocoded in pieces of `piece` frames, each with
    # `pad` frames of context either side; the context is cut off again and
    # the pieces butt-join exactly (sample-accurate, no fade needed because
    # each piece's kept middle saw the same context as one long pass would).
    n = mel.size(-1)
    if n <= piece + 2 * pad:
        return vocoder_fn(mel.float()).squeeze()
    out = []
    for start in range(0, n, piece):
        a, b = max(0, start - pad), min(n, start + piece + pad)
        w = vocoder_fn(mel[:, :, a:b].float()).squeeze()
        lo = (start - a) * hop
        hi = lo + (min(n, start + piece) - start) * hop
        out.append(w[lo:hi])
    return torch.cat(out)


def load():
    global MODELS
    if MODELS is None:
        t0 = time.time()
        args = types.SimpleNamespace(f0_condition=True, checkpoint=None, config=None, fp16=False)
        MODELS = seed.load_models(args)
        log(f"models loaded on {seed.device} in {time.time() - t0:.1f}s")
    return MODELS


@torch.no_grad()
def convert(source, voice, out, mode="speech", semitones=0, steps=30, cfg_rate=0.7):
    model, semantic_fn, f0_fn, vocoder_fn, campplus_model, mel_fn, mel_fn_args = load()
    device = seed.device
    sr = mel_fn_args["sampling_rate"]  # 44100 for the f0 model
    hop = 512
    max_context_window = sr // hop * 30
    overlap_frame_len = 16
    overlap_wave_len = overlap_frame_len * hop

    source_np = librosa.load(source, sr=sr)[0]
    voice_np = librosa.load(voice, sr=sr)[0][: sr * 25]  # the app sends at most 12 s
    n_out = len(source_np)

    source_audio = torch.tensor(source_np).unsqueeze(0).float().to(device)
    ref_audio = torch.tensor(voice_np).unsqueeze(0).float().to(device)

    src_16k = torchaudio.functional.resample(source_audio, sr, 16000)
    if src_16k.size(-1) <= 16000 * 30:
        S_alt = semantic_fn(src_16k)
    else:
        overlap_s = 5
        parts, buffer, done = [], None, 0
        while done < src_16k.size(-1):
            if buffer is None:
                chunk = src_16k[:, done:done + 16000 * 30]
            else:
                chunk = torch.cat([buffer, src_16k[:, done:done + 16000 * (30 - overlap_s)]], dim=-1)
            s = semantic_fn(chunk)
            parts.append(s if done == 0 else s[:, 50 * overlap_s:])
            buffer = chunk[:, -16000 * overlap_s:]
            done += 30 * 16000 if done == 0 else chunk.size(-1) - 16000 * overlap_s
        S_alt = torch.cat(parts, dim=1)

    ref_16k = torchaudio.functional.resample(ref_audio, sr, 16000)
    S_ori = semantic_fn(ref_16k)

    mel = mel_fn(source_audio.float())
    mel2 = mel_fn(ref_audio.float())
    target_lengths = torch.LongTensor([mel.size(2)]).to(device)
    target2_lengths = torch.LongTensor([mel2.size(2)]).to(device)

    feat2 = torchaudio.compliance.kaldi.fbank(ref_16k, num_mel_bins=80, dither=0, sample_frequency=16000)
    feat2 = feat2 - feat2.mean(dim=0, keepdim=True)
    style2 = campplus_model(feat2.unsqueeze(0))

    F0_ori = torch.from_numpy(f0_fn(ref_16k[0], thred=0.03)).float().to(device)[None]
    F0_alt = torch.from_numpy(f0_fn(src_16k[0], thred=0.03)).float().to(device)[None]
    log_f0_alt = torch.log(F0_alt + 1e-5)
    shifted = log_f0_alt.clone()
    voiced = F0_alt > 1
    if mode == "speech" and voiced.any() and (F0_ori > 1).any():
        # Speech: move the reference's intonation into your voice's range.
        shifted[voiced] = log_f0_alt[voiced] - torch.median(log_f0_alt[voiced]) + torch.median(torch.log(F0_ori[F0_ori > 1] + 1e-5))
    f0 = torch.exp(shifted)
    if semitones:
        f0[voiced] = f0[voiced] * (2 ** (semitones / 12))

    cond = model.length_regulator(S_alt, ylens=target_lengths, n_quantizers=3, f0=f0)[0]
    prompt = model.length_regulator(S_ori, ylens=target2_lengths, n_quantizers=3, f0=F0_ori)[0]

    max_source_window = max_context_window - mel2.size(2)
    done, chunks, previous = 0, [], None
    while done < cond.size(1):
        chunk_cond = cond[:, done:done + max_source_window]
        last = done + max_source_window >= cond.size(1)
        cat = torch.cat([prompt, chunk_cond], dim=1)
        vc = model.cfm.inference(cat, torch.LongTensor([cat.size(1)]).to(device), mel2, style2, None, steps,
                                 inference_cfg_rate=cfg_rate)
        vc = vc[:, :, mel2.size(-1):]
        wave = vocode(vocoder_fn, vc)[None, :]
        if done == 0:
            if last:
                chunks.append(wave[0].cpu().numpy())
                break
            chunks.append(wave[0, :-overlap_wave_len].cpu().numpy())
        elif last:
            chunks.append(seed.crossfade(previous.cpu().numpy(), wave[0].cpu().numpy(), overlap_wave_len))
            break
        else:
            chunks.append(seed.crossfade(previous.cpu().numpy(), wave[0, :-overlap_wave_len].cpu().numpy(), overlap_wave_len))
        previous = wave[0, -overlap_wave_len:]
        done += vc.size(2) - overlap_frame_len

    y = np.concatenate(chunks).astype(np.float32)
    # Exactly the reference's length, so word timings and pitch views line up.
    y = y[:n_out] if len(y) >= n_out else np.pad(y, (0, n_out - len(y)))
    peak = float(np.max(np.abs(y))) if len(y) else 0.0
    if peak > 0.98:
        y *= 0.98 / peak
    tmp = out + ".part.wav"
    torchaudio.save(tmp, torch.from_numpy(y)[None, :], sr)
    os.replace(tmp, out)
    return n_out / sr


def selftest():
    import tempfile
    sr = 44100
    t = np.linspace(0, 2, 2 * sr, endpoint=False)
    sweep = (0.3 * np.sin(2 * np.pi * (180 + 60 * t) * t)).astype(np.float32)
    deep = (0.3 * np.sin(2 * np.pi * 110 * t)).astype(np.float32)
    d = tempfile.mkdtemp()
    a, b, o = (os.path.join(d, n) for n in ("a.wav", "b.wav", "o.wav"))
    torchaudio.save(a, torch.from_numpy(sweep)[None], sr)
    torchaudio.save(b, torch.from_numpy(deep)[None], sr)
    t0 = time.time()
    convert(a, b, o, steps=10)
    info = torchaudio.info(o)
    assert info.num_frames == len(sweep), (info.num_frames, len(sweep))
    log(f"selftest ok in {time.time() - t0:.1f}s on {seed.device}")


def serve():
    load()
    print(json.dumps({"ready": True, "device": str(seed.device)}), file=_real_stdout, flush=True)
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        req = {}
        try:
            req = json.loads(line)
            t0 = time.time()
            dur = convert(req["source"], req["voice"], req["out"], req.get("mode", "speech"),
                          int(req.get("semitones", 0)), int(req.get("steps", 30)))
            reply = {"id": req.get("id"), "ok": True, "seconds": round(time.time() - t0, 2), "duration": round(dur, 3)}
        except Exception as e:  # report and keep serving
            import traceback
            traceback.print_exc(file=sys.stderr)
            reply = {"id": req.get("id"), "ok": False, "error": f"{type(e).__name__}: {e}"}
        print(json.dumps(reply), file=_real_stdout, flush=True)


if __name__ == "__main__":
    if "--download" in sys.argv:
        load()
    elif "--selftest" in sys.argv:
        selftest()
    else:
        serve()
