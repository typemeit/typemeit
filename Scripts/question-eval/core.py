"""Pure logic for the question eval: cases into items, results into scores.
No I/O, so tests run on fixture data.

A case is a written meeting: utterances in order, each the stretch the live splitter would hand
on, labelled `ask` (a question an assistant with the company's data, code and docs could answer
now: what the pill is for), `question` (any other question: for a person, small talk, rhetorical,
a quick check) or nothing (not a question).

An item is what a system sees: one utterance, whole or cut after its first k words (the live
transcript mid-sentence), with the utterances before it as context. A system answers each item
with `show` (would the pill be up now) and optionally a `score`."""
import re, statistics

LABELS = ('ask', 'question')
TARGETS = {'ask': {'ask'}, 'question': {'ask', 'question'}}
YOU = 'You'
# Utterances of the conversation before the item, as QuestionCheck.contextSentences gives the
# app's check.
CONTEXT_UTTERANCES = 6

def words(text):
    return text.split()

def bare(text):
    """Text as a speech model that writes no punctuation or capitals would give it."""
    return ' '.join(re.sub(r"[^\w'’-]", '', w).lower() for w in words(text) if re.sub(r"[^\w]", '', w))

def check(cases):
    """Problems with a list of cases, one line each; empty when they are fine."""
    problems, names = [], set()
    for ci, case in enumerate(cases):
        name = case.get('name')
        if not name:
            problems.append(f'case {ci}: no name')
            continue
        if name in names:
            problems.append(f'{name}: name used twice')
        names.add(name)
        utterances = case.get('utterances') or []
        if not utterances:
            problems.append(f'{name}: no utterances')
        for ui, u in enumerate(utterances):
            if not u.get('speaker'):
                problems.append(f'{name}#{ui}: no speaker')
            if not words(u.get('text', '')):
                problems.append(f'{name}#{ui}: no text')
            if u.get('label') not in (None, *LABELS):
                problems.append(f"{name}#{ui}: label {u.get('label')!r} is not one of {', '.join(LABELS)}")
    return problems

def item_id(case, index, k):
    return f'{case}#{index}@{k}'

def items(cases, prefixes=False, bare_text=False, context=CONTEXT_UTTERANCES):
    """Every item the cases make: each utterance whole, and with `prefixes` also cut after each
    word. `bare_text` strips punctuation and capitals from the utterance and its context."""
    shape = bare if bare_text else (lambda t: t)
    out = []
    for case in cases:
        utterances = case['utterances']
        for i, u in enumerate(utterances):
            ws = words(shape(u['text']))
            before = [f"{p['speaker']}: {shape(p['text'])}" for p in utterances[max(0, i - context):i]]
            for k in (range(1, len(ws) + 1) if prefixes else [len(ws)]):
                out.append({'id': item_id(case['name'], i, k), 'case': case['name'], 'index': i, 'k': k, 'n': len(ws),
                            'speaker': u['speaker'], 'track': 'mic' if u['speaker'] == YOU else 'others',
                            'text': ' '.join(ws[:k]), 'context': before})
    return out

def labelled(cases):
    """(case, index) -> (label, text) for every utterance."""
    return {(c['name'], i): (u.get('label'), u['text']) for c in cases for i, u in enumerate(c['utterances'])}

def outcomes(item_list, results, threshold=None):
    """Per utterance: {n, shown_at, dropped, missing}. `shown_at` is the first k at which the pill
    was up (None if never); `dropped` says it went down again before the utterance ended. With a
    threshold, `show` is score >= threshold instead of the system's own answer."""
    per = {}
    for it in item_list:
        key = (it['case'], it['index'])
        o = per.setdefault(key, {'n': it['n'], 'ks': [], 'missing': 0})
        r = results.get(it['id'])
        if r is None:
            o['missing'] += 1
            continue
        if threshold is None:
            up = bool(r.get('show'))
        else:
            up = r.get('score') is not None and r['score'] >= threshold
        o['ks'].append((it['k'], up))
    for o in per.values():
        ks = sorted(o.pop('ks'))
        ups = [k for k, up in ks if up]
        o['shown_at'] = ups[0] if ups else None
        o['dropped'] = bool(ups) and not ks[-1][1]
    return per

def score(cases, item_list, results, target='ask', threshold=None):
    """Precision, recall and timing of the pill against the labels. A pill that came up at any
    point counts as offered: a pop-up that flashes and goes is still a pop-up."""
    labels = labelled(cases)
    wanted = TARGETS[target]
    per = outcomes(item_list, results, threshold)
    tp, fp, fn, early, dropped, missing = [], [], [], [], 0, 0
    for key, o in per.items():
        label, text = labels[key]
        missing += o['missing']
        shown = o['shown_at'] is not None
        dropped += o['dropped']
        row = {'case': key[0], 'index': key[1], 'label': label, 'text': text, 'shown_at': o['shown_at'], 'n': o['n']}
        if label in wanted and shown:
            tp.append(row)
            early.append(o['n'] - o['shown_at'])
        elif shown:
            fp.append(row)
        elif label in wanted:
            fn.append(row)
    precision = len(tp) / (len(tp) + len(fp)) if tp or fp else None
    recall = len(tp) / (len(tp) + len(fn)) if tp or fn else None
    f1 = 2 * precision * recall / (precision + recall) if precision and recall else None
    times = [r['ms'] for r in results.values() if r.get('ms') is not None]
    return {
        'target': target, 'utterances': len(per), 'positives': len(tp) + len(fn),
        'tp': len(tp), 'fp': len(fp), 'fn': len(fn),
        'precision': precision, 'recall': recall, 'f1': f1,
        # Of the wanted questions the pill caught: how many it caught before their last word,
        # and how many words before the end, the median of those.
        'before_end': sum(1 for e in early if e > 0), 'median_words_early': statistics.median(early) if early else None,
        'dropped': dropped, 'missing': missing,
        'median_ms': statistics.median(times) if times else None, 'p95_ms': percentile(times, 95),
        'false_pills': fp, 'missed': fn,
    }

def percentile(values, p):
    if not values:
        return None
    ordered = sorted(values)
    return ordered[min(len(ordered) - 1, max(0, round(p / 100 * len(ordered) + 0.5) - 1))]

def thresholds(results, steps=10):
    """Up to `steps` + 1 thresholds spread over the scores the results hold."""
    scores = sorted({r['score'] for r in results.values() if r.get('score') is not None})
    if not scores:
        return []
    if len(scores) <= steps + 1:
        return scores
    return [scores[round(i * (len(scores) - 1) / steps)] for i in range(steps + 1)]

def counted(n, singular, plural=None):
    return f"{n:,} {singular if n == 1 else plural or singular + 's'}"
