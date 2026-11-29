"""Shared pieces of the cloud transcripts tried as the next eval reference: each vendor module
(assemblyai.py, aircaps.py, deepinfra.py) returns cached words [{text, startMs, endMs, speaker}],
and the adapters in systems/ and diarizers/ turn them into text and speaker segments."""
from concurrent.futures import ThreadPoolExecutor
import store

# Jobs run on the vendor's servers, so several clips go at once; the Mac only uploads and polls.
PARALLEL_JOBS = 6

def speakers_for(path):
    """Whether the clip at this audio path gets speaker labels (the others and room tracks)."""
    return {store.clip_audio(c): c['speakers'] for c in store.clips()}[str(path)]

def text(words):
    return ' '.join(w['text'] for w in words)

def segments(words):
    """Consecutive words with one speaker become one segment."""
    merged = []
    for w in words:
        if merged and merged[-1]['speaker'] == w['speaker']:
            merged[-1]['endMs'] = w['endMs']
        else:
            merged.append({'startMs': w['startMs'], 'endMs': w['endMs'], 'speaker': w['speaker']})
    return merged

def transcribe_all(items, words_for):
    """{id: text} for systems/ adapters; words_for(path, speaker_labels) -> words."""
    with ThreadPoolExecutor(PARALLEL_JOBS) as pool:
        texts = pool.map(lambda i: text(words_for(i['path'], speakers_for(i['path']))), items)
        return dict(zip((i['id'] for i in items), texts))
