#!/bin/bash
# Sets up the song splitter: Demucs (MIT licence, installed separately, not
# part of Shadow Studio's code), a Python 3.10 environment and the model.
# Safe to re-run; each step is skipped once done.
#
#   setup.sh <install-dir> <separate.py>
#
# Prints "STEP <n>/<total> <text>" lines for the app's progress display and
# "DONE" at the end.
set -euo pipefail

DIR="${1:?install dir}"
SCRIPT="$(cd "$(dirname "${2:?separate.py}")" && pwd)/$(basename "$2")"
TOTAL=4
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

echo "STEP 2/$TOTAL Setting up Python (about 400 MB)"
rm -f "$DIR/.installed"
if [ ! -x .venv/bin/python ]; then
  "$UV" venv -q --python 3.10 .venv
fi
"$UV" pip install -q --python .venv/bin/python \
  demucs==4.0.1 torch==2.5.1 torchaudio==2.5.1 numpy==1.26.4 soundfile==0.12.1 \
  julius==0.2.8 einops==0.8.2 lameenc==1.9.0 openunmix==1.3.0 dora-search==0.1.13 \
  omegaconf==2.4.0 pyyaml==6.0.4 tqdm==4.70.1 submitit==1.5.4 cloudpickle==3.1.3 \
  retrying==1.4.2 treetable==0.2.6

cp "$SCRIPT" "$DIR/separate.py"

echo "STEP 3/$TOTAL Downloading the model (about 80 MB)"
.venv/bin/python "$DIR/separate.py" --download

echo "STEP 4/$TOTAL Checking it works"
.venv/bin/python "$DIR/separate.py" --selftest

rm -rf "$UV_CACHE_DIR"
touch "$DIR/.installed"
echo "DONE"
