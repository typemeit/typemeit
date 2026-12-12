"""Cohere Transcribe 2 Nano (CohereLabs/cohere-transcribe-2.0-nano, 450M, Apache-2.0), run the way
cohere2 runs the 2B model (912 MB of weights)."""
from . import cohere2

NAME = 'cohere2-nano'

def transcribe(items):
    return cohere2.transcribe_model('cohere-transcribe-2.0-nano', NAME, items)
