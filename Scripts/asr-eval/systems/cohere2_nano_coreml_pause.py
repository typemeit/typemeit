"""cohere2-nano-coreml with windows of at most 30 s cut at the quietest point, the windows the PyTorch
cohere2-nano run used, so the two compare model for model."""
from . import cohere2_nano_coreml

NAME = 'cohere2-nano-coreml-pause'

def transcribe(items):
    return cohere2_nano_coreml.transcribe_chunked('pause', NAME, items)
