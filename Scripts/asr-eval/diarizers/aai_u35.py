"""The reference's own speaker labels (AssemblyAI Universal-3.5 Pro) as a diarizer, so a who
set can put a candidate reference's labels against them. Run with ASSEMBLYAI_PROMPT='', as
speaker references are unprompted."""
import assemblyai, cloud_refs

NAME = 'aai_u35'

def diarize(path):
    return cloud_refs.segments(assemblyai.words(assemblyai.transcribe(path, True)))
