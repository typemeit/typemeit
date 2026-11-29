"""AssemblyAI STT-3.7's speaker labels, from the same cached response as systems/aai_stt37.py."""
import cloud_refs
from systems import aai_stt37

NAME = 'aai_labels_stt37'

def diarize(path):
    return cloud_refs.segments(aai_stt37.words(path, True))
