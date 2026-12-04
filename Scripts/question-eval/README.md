# question-eval

Scores how well a system spots the questions the meeting pill should offer to send to Claude,
and how early: whether it can put the pill up while the question is still being asked.

Each case in `cases.json` is a written meeting, cut into the utterances the live splitter would
hand on. Every utterance has one of three labels:

- `ask`: a question an assistant with read access to the company's databases, analytics, code
  and docs could answer right now. This is what the pill is for, and the same line
  `QuestionCheck` draws.
- `question`: any other question: for a person about their own views or plans, small talk,
  rhetorical, a quick check ("can you see my screen?").
- no label: not a question, including sentences that open like one ("What I'd like is…").

The cases are invented: the repo is public, so real meetings never go in it. The labels are one
person's judgement; read them before trusting a score, and fix the ones you disagree with.

## Running it

```sh
make question-eval ARGS="check"                    # validate cases.json and count the labels
make question-eval ARGS="run rule"                 # one system over every utterance, whole
make question-eval ARGS="run rule --prefixes"      # and over every cut, word by word: the live pill
make question-eval ARGS="run rule --bare"          # no punctuation or capitals, as a streaming model may give
make question-eval ARGS="score"                    # every run so far, side by side
make question-eval ARGS="score --target question"  # any question, not only ones for Claude
make question-eval ARGS="misses rule+prefixes"     # the false pills and the missed questions, to read
make question-eval ARGS="sweep NAME"               # a run with scores, at a range of thresholds
make question-eval-test                            # unit tests, fixture data only
```

`--prefixes` and `--bare` combine. Results go to `build/question-eval/results/<run>.jsonl`, one
line per item: `{id, show, score?, ms, verdict?}`. A Swift run appends to its file and skips the
items already in it, so a long run picks up where it stopped; delete the file to start again.

Private meetings stay outside the repo: write a cases file in the same shape under the app's
support folder and point both at it, e.g.
`QUESTION_EVAL_DIR=~/Library/Application\ Support/TypeMeIt/question-eval make question-eval ARGS="--cases <file> run rule"`.

## Systems

| System | What it runs | Needs |
|---|---|---|
| `mark` | up on a question mark, as `SentenceSplitter` waits for | Python |
| `opener` | up when the first word opens a question, or on a question mark | Python |
| `rule` | the app's `WakePhrase` and `QuestionRule`, compiled from `TypeMeIt/Meetings/QuestionSpotter.swift` | `swiftc` |
| `haiku` | the app's `QuestionCheck` (Claude Code on Haiku) on every item | Claude Code; about 4–5 s and $0.003 an item (QuestionCheck's own measure) |
| `rule-haiku` | the shipped pair: `rule`, then `QuestionCheck` on what it lets through | as `haiku`, only on what `rule` offers |
| `apple` | `QuestionCheck`'s own instructions and prompt on Apple Intelligence, guided to ask or skip | macOS 26 with Apple Intelligence on |

The Swift systems go through `run.sh`, which compiles `swift/` with the app's own
`QuestionSpotter.swift` and `QuestionCheck.swift`, so a change to the rule or the check's prompt is
what gets scored. `swift/ClaudeRun.swift` stands in for the app's `ClaudeRun`, which needs the rest
of the app; it runs `claude` with QuestionCheck's arguments. The user's past answers from
`QuestionLog` are left out of the check's instructions: the eval has none.

`haiku` with `--prefixes` is one Claude Code run per word, about 930 runs on the shipped cases:
use `--limit` or score it on whole utterances.

A new system, such as a trained classifier, can be added either way: a function in `systems.py`
that returns `{show, score}`, or a case in `swift/main.swift`. Give it a `score` and `sweep` shows
where to set its threshold.

## Reading the score

- `prec`: of the pills shown, the share that were wanted. A pill that came up at any point counts,
  even if it went down again: a pop-up that flashes is still a pop-up.
- `recall`: of the wanted questions, the share that got a pill.
- `pills`: how many pills were shown in all.
- `early`: of the wanted questions caught, how many were caught before their last word. Only a
  `--prefixes` run can catch one early.
- `drop`: pills that went down again before the utterance ended.
- `ms`, `p95`: time per item, median and 95th percentile.

## First scores

On the shipped cases (8 meetings, 127 utterances, 34 `ask`), 2026-12-04:

| Run | prec | recall | early |
|---|---|---|---|
| `rule` | 100% | 35% | 0 of 12 |
| `rule+bare` | 100% | 3% | 0 of 1 |
| `rule+prefixes` | 100% | 35% | 1 of 12 (the `TMI, …` question) |
| `mark` | 47% | 74% | 0 of 25 |
| `opener+prefixes` | 46% | 91% | 28 of 31 |

The rule never offers a wrong question, but misses two in three, and with no punctuation nearly
all of them. A question mark alone finds three in four but half its pills are for questions
Claude cannot answer. Opening words catch nearly every question early, at the same precision.
`haiku`, `rule-haiku` and `apple` need a Mac and have not been run yet.
