"""Trial-only: the app path with Nano chosen, built against FluidAudio 0.18.7, cached apart from shipped_nano."""
import os

from . import fluid_common
from .shipped import RUN
from .shipped_nano import MODEL_DIR

NAME = 'shipped-nano-0187'

def transcribe(items):
    if not MODEL_DIR.exists():
        raise SystemExit(f'{MODEL_DIR} missing: run make asr-model MODEL=nano')
    os.environ.update(TYPEMEIT_SPEECH_MODEL='nano', TYPEMEIT_ASR_DIR=str(MODEL_DIR))
    return fluid_common.transcribe_by(lambda kind: [str(RUN), kind], NAME, items)
