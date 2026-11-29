"""AssemblyAI STT-3.7, tried as the next eval reference (assemblyai.py, model STT_37)."""
import assemblyai, cloud_refs

NAME = 'aai-stt37'

def words(path, speaker_labels):
    return assemblyai.words(assemblyai.transcribe(path, speaker_labels, assemblyai.STT_37))

def transcribe(items):
    return cloud_refs.transcribe_all(items, words)
