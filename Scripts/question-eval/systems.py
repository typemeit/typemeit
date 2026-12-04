"""Baselines that need nothing but Python. Each takes an item and returns {show, score}.
The systems that run the app's own code are in swift/ (run.sh)."""
import re

OPENERS = frozenset('what whats who whos when where why how which is are was were do does did have has can could would will should shall any anyone anybody'.split())

def _first(text):
    first = text.split()[0] if text.split() else ''
    return re.sub(r"[^\w]", '', first.lower())

def mark(item):
    """Up only on a question mark: what the app's SentenceSplitter waits for."""
    return {'show': item['text'].rstrip().endswith('?'), 'score': None}

def opener(item):
    """Up as soon as the utterance opens like a question, or ends with a question mark. The
    cheapest guess that can fire mid-sentence."""
    return {'show': _first(item['text']) in OPENERS or item['text'].rstrip().endswith('?'), 'score': None}

SYSTEMS = {'mark': mark, 'opener': opener}
