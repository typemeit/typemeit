"""Cohere Transcribe 2 (CohereLabs/cohere-transcribe-2.0, 2B, Apache-2.0) through transformers on the
GPU (MPS, bfloat16), verbatim mode, language set to English, in a subprocess (cohere2_worker.py).
transformers main and torch need their own venv, build/asr-eval-venv-cohere2 (Python 3.13); the weights
go to build/asr-eval-models/<model>. prepare() makes both on first use (4.3 GB for this model)."""
import pathlib, subprocess
from . import fluid_common

NAME = 'cohere2'
MODEL = 'cohere-transcribe-2.0'
VENV = fluid_common.REPO / 'build/asr-eval-venv-cohere2'
MODELS = fluid_common.REPO / 'build/asr-eval-models'
PYTHON = '/opt/homebrew/bin/python3.13'
PACKAGES = ['transformers[torch,audio] @ git+https://github.com/huggingface/transformers', 'soundfile', 'huggingface_hub']
WORKER = pathlib.Path(__file__).with_name('cohere2_worker.py')

def prepare(model):
    python = VENV / 'bin/python'
    if not python.exists():
        subprocess.run([PYTHON, '-m', 'venv', str(VENV)], check=True)
        subprocess.run([str(VENV / 'bin/pip'), 'install', '-q', *PACKAGES], check=True)
    if not (MODELS / model / 'model.safetensors').exists():
        subprocess.run([str(python), '-c', 'import sys; from huggingface_hub import snapshot_download; '
                        'snapshot_download(sys.argv[1], local_dir=sys.argv[2], allow_patterns=["*.json", "*.jinja", "model.safetensors", "alignment_tokenizer/*"])',
                        f'CohereLabs/{model}', str(MODELS / model)], check=True)
    return str(python)

def transcribe_model(model, name, items):
    python = prepare(model)
    return fluid_common.transcribe_by(lambda kind: [python, str(WORKER), str(MODELS / model)], name, items)

def transcribe(items):
    return transcribe_model(MODEL, NAME, items)
