"""The app's own speech path with Nano chosen in settings: the Nano tar `make asr-model MODEL=nano`
builds, run through the same Transcriber as shipped."""
import os

from . import fluid_common
from .shipped import RUN

NAME = 'shipped-nano'
MODEL_DIR = fluid_common.REPO / 'build/asr/cohere-transcribe-2-nano-98f452ae'

def transcribe(items):
    if not MODEL_DIR.exists():
        raise SystemExit(f'{MODEL_DIR} missing: run make asr-model MODEL=nano')
    os.environ.update(TYPEMEIT_SPEECH_MODEL='nano', TYPEMEIT_ASR_DIR=str(MODEL_DIR))
    return fluid_common.transcribe_by(lambda kind: [str(RUN), kind], NAME, items)
