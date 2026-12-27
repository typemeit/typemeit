"""Trial-only: the app path built against FluidAudio 0.18.8, cached apart from shipped."""
from . import fluid_common
from .shipped import RUN

NAME = 'shipped-0188'

def transcribe(items):
    return fluid_common.transcribe_by(lambda kind: [str(RUN), kind], NAME, items)
