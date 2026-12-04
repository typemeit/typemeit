#!/usr/bin/env python3
"""Scores question spotting on written meetings. See README.md.
usage: qeval.py check|run|score|sweep|misses ..."""
import argparse, json, os, pathlib, subprocess, sys, time

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import core, systems

SWIFT_SYSTEMS = ('rule', 'haiku', 'rule-haiku', 'apple')

def out_dir():
    return pathlib.Path(os.environ.get('QUESTION_EVAL_DIR', HERE.parents[1] / 'build' / 'question-eval'))

def load_cases(path):
    cases = json.loads(pathlib.Path(path).read_text())
    problems = core.check(cases)
    if problems:
        sys.exit('\n'.join(problems))
    return cases

def run_name(system, prefixes, bare):
    return system + ('+prefixes' if prefixes else '') + ('+bare' if bare else '')

def parse_run(name):
    parts = name.split('+')
    return parts[0], 'prefixes' in parts[1:], 'bare' in parts[1:]

def write_jsonl(path, rows):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(''.join(json.dumps(r) + '\n' for r in rows))

def read_jsonl(path):
    return [json.loads(line) for line in path.read_text().splitlines() if line.strip()]

def cmd_check(args):
    cases = load_cases(args.cases)
    us = [u for c in cases for u in c['utterances']]
    count = lambda label: sum(1 for u in us if u.get('label') == label)
    print(f"{core.counted(len(cases), 'case')}, {core.counted(len(us), 'utterance')}: "
          f"{count('ask')} ask, {count('question')} other questions, {count(None)} not questions")

def cmd_run(args):
    cases = load_cases(args.cases)
    name = run_name(args.system, args.prefixes, args.bare)
    item_list = core.items(cases, prefixes=args.prefixes, bare_text=args.bare)
    if args.limit:
        item_list = item_list[:args.limit]
    out = out_dir() / 'results' / f'{name}.jsonl'
    if args.system in systems.SYSTEMS:
        rows = []
        for it in item_list:
            start = time.perf_counter()
            r = systems.SYSTEMS[args.system](it)
            rows.append({'id': it['id'], **r, 'ms': (time.perf_counter() - start) * 1000})
        write_jsonl(out, rows)
    elif args.system in SWIFT_SYSTEMS:
        items_path = out_dir() / 'items' / f'{name}.jsonl'
        write_jsonl(items_path, item_list)
        custom = ['--custom-words', ','.join(args.custom_words)] if args.custom_words else []
        subprocess.run([str(HERE / 'run.sh'), args.system, str(items_path), str(out), *custom], check=True)
    else:
        sys.exit(f"unknown system {args.system}: {', '.join([*systems.SYSTEMS, *SWIFT_SYSTEMS])}")
    print(f"{name}: {core.counted(len(item_list), 'item')} -> {out}")

def runs(names):
    folder = out_dir() / 'results'
    if names:
        return names
    return sorted(p.stem for p in folder.glob('*.jsonl')) if folder.exists() else []

def load_run(cases, name):
    system, prefixes, bare = parse_run(name)
    item_list = core.items(cases, prefixes=prefixes, bare_text=bare)
    results = {r['id']: r for r in read_jsonl(out_dir() / 'results' / f'{name}.jsonl')}
    return item_list, results

def pct(x):
    return '-' if x is None else f'{x:.0%}'

def num(x, fmt='{:.0f}'):
    return '-' if x is None else fmt.format(x)

HEADER = f"{'run':<28} {'prec':>5} {'recall':>6} {'f1':>5} {'pills':>5} {'early':>9} {'drop':>4} {'ms':>7} {'p95':>7}"

def row(name, s):
    early = f"{s['before_end']}/{s['tp']}" if s['tp'] else '-'
    line = (f"{name:<28} {pct(s['precision']):>5} {pct(s['recall']):>6} {pct(s['f1']):>5} {s['tp'] + s['fp']:>5} "
            f"{early:>9} {s['dropped']:>4} {num(s['median_ms']):>7} {num(s['p95_ms']):>7}")
    return line + (f"  ({core.counted(s['missing'], 'item')} missing)" if s['missing'] else '')

def cmd_score(args):
    cases = load_cases(args.cases)
    names = runs(args.runs)
    if not names:
        sys.exit('no results yet: run a system first, e.g. qeval.py run opener')
    first = None
    print(HEADER)
    for name in names:
        s = core.score(cases, *load_run(cases, name), target=args.target)
        first = first or s
        print(row(name, s))
    print(f"\ntarget {args.target}: {first['positives']} of {first['utterances']} utterances. "
          "pills = pop-ups shown; early = wanted questions caught before their last word; "
          "drop = pills that went down again before the end; ms = per item")

def cmd_sweep(args):
    cases = load_cases(args.cases)
    item_list, results = load_run(cases, args.run)
    ts = core.thresholds(results, args.steps)
    if not ts:
        sys.exit(f'{args.run} has no scores to sweep')
    print(HEADER.replace('run ', 'threshold', 1))
    for t in ts:
        print(row(f'{t:.3f}', core.score(cases, item_list, results, target=args.target, threshold=t)))

def cmd_misses(args):
    cases = load_cases(args.cases)
    s = core.score(cases, *load_run(cases, args.run), target=args.target)
    for title, rows in (('pills it should not have shown', s['false_pills']), ('questions it missed', s['missed'])):
        print(f"{title} ({len(rows)}):")
        for r in rows:
            at = '' if r['shown_at'] is None else f" [up at word {r['shown_at']} of {r['n']}]"
            print(f"  {r['case']}#{r['index']} {r['label'] or '-'}: {r['text']}{at}")
        print()

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--cases', default=HERE / 'cases.json', help='cases file; a private one lives outside the repo')
    sub = p.add_subparsers(dest='cmd', required=True)
    sub.add_parser('check', help='validate the cases and count the labels').set_defaults(fn=cmd_check)
    r = sub.add_parser('run', help='run a system over the items, writing results/<run>.jsonl')
    r.add_argument('system')
    r.add_argument('--prefixes', action='store_true', help='also every cut of each utterance, word by word (the live pill)')
    r.add_argument('--bare', action='store_true', help='no punctuation or capitals, as a streaming model may give')
    r.add_argument('--limit', type=int, help='only the first N items')
    r.add_argument('--custom-words', nargs='*', help="the user's own words, for QuestionRule")
    r.set_defaults(fn=cmd_run)
    for name, fn, help_text in (('score', cmd_score, 'precision, recall and timing per run'),):
        s = sub.add_parser(name, help=help_text)
        s.add_argument('runs', nargs='*', help='run names, e.g. rule+bare; default every run')
        s.add_argument('--target', choices=core.TARGETS, default='ask')
        s.set_defaults(fn=fn)
    s = sub.add_parser('sweep', help="a run's scores at a range of thresholds")
    s.add_argument('run')
    s.add_argument('--target', choices=core.TARGETS, default='ask')
    s.add_argument('--steps', type=int, default=10)
    s.set_defaults(fn=cmd_sweep)
    s = sub.add_parser('misses', help='the false pills and missed questions of one run')
    s.add_argument('run')
    s.add_argument('--target', choices=core.TARGETS, default='ask')
    s.set_defaults(fn=cmd_misses)
    args = p.parse_args()
    args.fn(args)

if __name__ == '__main__':
    main()
