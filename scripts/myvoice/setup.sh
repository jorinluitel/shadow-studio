#!/bin/bash
# Sets up the "Reference in my voice" helper: Seed-VC (GPL-3.0, installed
# separately, not part of Shadow Studio's code), a Python 3.10 environment and
# the model files. Safe to re-run; each step is skipped once done.
#
#   setup.sh <install-dir> <server.py>
#
# Prints "STEP <n>/<total> <text>" lines for the app's progress display and
# "DONE" at the end.
set -euo pipefail

DIR="${1:?install dir}"
SERVER="$(cd "$(dirname "${2:?server.py}")" && pwd)/$(basename "$2")"
SEEDVC_COMMIT=51383efd921027683c89e5348211d93ff12ac2a8
TOTAL=5
mkdir -p "$DIR"
cd "$DIR"
export UV_PYTHON_INSTALL_DIR="$DIR/python"
export UV_CACHE_DIR="$DIR/.uv-cache"
# Slow connections: big downloads (Python, PyTorch) need longer than 30 s.
export UV_HTTP_TIMEOUT="${UV_HTTP_TIMEOUT:-600}"

echo "STEP 1/$TOTAL Getting the installer"
UV="$(command -v uv || true)"
if [ -z "$UV" ] && [ -x "$DIR/bin/uv" ]; then UV="$DIR/bin/uv"; fi
if [ -z "$UV" ]; then
  curl -LsSf https://astral.sh/uv/install.sh | env UV_INSTALL_DIR="$DIR/bin" UV_NO_MODIFY_PATH=1 sh >/dev/null
  UV="$DIR/bin/uv"
fi

echo "STEP 2/$TOTAL Getting Seed-VC"
if [ ! -d seed-vc/.git ]; then
  rm -rf seed-vc
  git clone -q https://github.com/Plachtaa/seed-vc.git seed-vc
fi
git -C seed-vc fetch -q origin "$SEEDVC_COMMIT" 2>/dev/null || true
git -C seed-vc checkout -q "$SEEDVC_COMMIT"

echo "STEP 3/$TOTAL Setting up Python (about 1 GB)"
rm -f "$DIR/.installed"
if [ ! -x .venv/bin/python ]; then
  "$UV" venv -q --python 3.10 .venv
fi
"$UV" pip install -q --python .venv/bin/python \
  torch==2.5.1 torchaudio==2.5.1 \
  numpy==1.26.4 scipy==1.13.1 librosa==0.10.2 soundfile==0.12.1 \
  munch==4.0.0 einops==0.8.0 pyyaml "huggingface-hub>=0.28.1,<1" \
  transformers==4.46.3 descript-audio-codec==1.0.0 accelerate==1.1.1

cp "$SERVER" "$DIR/server.py"

echo "STEP 4/$TOTAL Downloading the voice model (about 1.5 GB)"
.venv/bin/python "$DIR/server.py" --download

echo "STEP 5/$TOTAL Checking it works"
.venv/bin/python "$DIR/server.py" --selftest

rm -rf "$UV_CACHE_DIR"
touch "$DIR/.installed"
echo "DONE"
