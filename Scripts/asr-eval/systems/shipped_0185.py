"""Trial-only: the app path built against FluidAudio 0.18.5, cached apart from shipped and shipped_next."""
from . import fluid_common
from .shipped import RUN

NAME = 'shipped-0185'

def transcribe(items):
    return fluid_common.transcribe_by(lambda kind: [str(RUN), kind], NAME, items)
