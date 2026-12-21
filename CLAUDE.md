# type me it

## The repo is public: no personal data

github.com/typemeit/typemeit is public since 2026-10-26. Everything pushed —
code, tests, eval cases, screenshots, commit messages, branch names, PR titles,
bodies and comments — is readable by anyone. None of it may hold personal data
from dictations, meetings or accounts: people's names, emails, phone numbers,
Meet codes, calendar or chat titles, transcript text, avatars. Use invented
fixtures and describe a bug generically ("a Meet name with a bracketed
nickname"). Screenshots of a real account are blanked before their first commit
(see `scrub()` in `Scripts/store/*/generate.py`). Grep the staged diff for the
real names you worked from before every commit; once pushed, removing it means
recreating the repo.

## Two calls joined as one is the worst failure

A meeting that holds two calls is the worst thing the app can do to the
user's data: the first call's transcript and summary are thrown away, its
people get the wrong names, and the user finds out later from the list.
Code that joins recordings into one meeting joins only when it is certain
they are the same call: the same Meet code or huddle channel, read from the
window on both sides. When either side is unknown, they stay two meetings;
one call kept as two loses nothing. `MeetingMerge.previous` treated an
unread Meet code as a match until 2026-12-05, and joined two calls 5 minutes
apart; the same class of bug had joined calls twice before.

## English only

The app transcribes and cleans up English only; the speech model is English
(docs/app-store.md). Don't build features or write eval cases for other
languages. The clean-up prompt's keep-the-language rule stays anyway: removing
it made the model contract and drop words in English transcripts (18 eval
failures).

## Running a build locally

Debug builds are a separate app, `type me it dev` (bundle id `it.typeme.typemeit.dev`),
signed with the Developer ID certificate. Run it straight from DerivedData; never copy
a build over `/Applications/type me it.app`, which is the user's release install.

```sh
DEVELOPMENT_TEAM=Z28DW76Y3W xcodegen generate
xcodebuild -project TypeMeIt.xcodeproj -scheme TypeMeIt -configuration Debug -derivedDataPath /tmp/typemeit-dd build 'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) Diarizer'
open "/tmp/typemeit-dd/Build/Products/Debug/type me it dev.app"
```

The condition is needed because xcodebuild leaves FluidAudio's default package traits
off, which hides its diarizer; the release scripts pass it too.

`/tmp/typemeit-dd` is shared by every worktree, and is not a tidiness choice: a
`-derivedDataPath` inside the worktree gives each one its own full copy of the build,
which reached 24.6 GB across nine worktrees. Sharing it also means a second worktree
rebuilds only what its own diff changed instead of starting cold. Two worktrees must
not build at once, which the one-dev-instance rule below already requires.

Only one dev instance may run at a time. Other worktrees build the same app, so
check for and stop any running copy before launching yours:

```sh
pgrep -fil "type me it dev.app/Contents/MacOS"
pkill -fi "type me it dev.app/Contents/MacOS"
```

Because the signature is stable, macOS keeps the dev app's Microphone and Accessibility
grants across rebuilds. They are granted once through the dev app's
own onboarding. The dev app has its own UserDefaults, so settings and onboarding state
do not carry over from the release app.

The settings window opens from the menu bar puff → "type me it"; the app menu has no
settings item. Opening the build path again on a running instance also reopens it.
Avoid `open -a "type me it dev"`: with several worktree builds registered, Launch
Services may start another worktree's copy.

## Copy: less is more

Every string the user sees — group titles, row labels, captions, empty states,
menu items — is written short. Cut hedging and cut throat-clearing before you
cut information; a one-word title beats a three-word one whenever the row it
sits over already tells the reader what the numbers are. When you find yourself
writing an explainer inside a label, the label is wrong. This rule holds even
when a longer version scans fine on its own: on a page of short strings a long
one snags, and the page reads as noisier than it is.

## Settings rows: help vs caption

`SquareSettingsRow` takes two strings under its label, and each has one job:

- `help:` (the ? popup) says what the setting does: explanations, examples,
  consequences, warnings.
- `caption:` (sub text) shows a value, never an explanation: a file path, or
  why the row is blocked right now.

Write both the same way: no full stops, parts joined with " · ", never a
newline. The off state reads "off: …". A blocked row says "needs …" or names
the state ("apple intelligence is off"); the button beside it gives the fix,
so the caption doesn't repeat it.

## Design system specimens are interactive

A gallery specimen shows a part once, live, not one copy per state. Hover, press, open and any change a click makes happen in the same specimen, so a part that folds folds, and a flow such as ask → answer runs through its stages. Separate lines are for real variants that can't be reached by using the part: disabled, a different shape, different content.

## Eval variants are observed, never predicted

An `alsoAccepted` entry in `Scripts/cleanup-eval/cases.json` records an output
the model actually produced in a run and that was judged fine. Do not add one
because the model might plausibly do something; run `make eval`, read the
output, then add it with a `why` that says what was seen. Behaviour that is
pure code (digits, lists, quotes, the safe contractions) is tested in
`TypeMeItTests`, not with eval cases.

## Granted wishes join the eval

A case with a `wish` field is one the pipeline does not pass yet. When a change
makes a wish pass, delete its `wish` field in the same change, so the case
guards that behaviour from then on and `make eval` fails if it regresses. A wish
passed only by a model output that varies between runs stays a wish until it
passes on repeated runs.

## Counts agree with their noun

A string that shows a count next to a noun goes through `counted(n, "word")`
(TypeMeIt/Plural.swift), so it reads "1 word" and "2 words". Never write
"\(n) words" or "word(s)" in anything the user sees.

## UI changes check the website shots

When a change alters anything the app draws, run `make site-shots` in the
same change, before calling it done, and commit whatever it changes in
`web/shots/`. Don't judge by reading whether a shot would change: run it.
It needs no Accessibility or Screen Recording grant (the dev app saves its
own window through `-snapshot`), so it runs from any shell, this one
included. If no shot changes, say so in the PR description.
A `v*` tag retakes them again on a CI Mac (release.yml's `site-shots`),
commits any change to main and deploys the site, so the live site always
shows the released app.

## New models join the model scout

When a change adds a model, or swaps one, for any feature, add it to the
model list in `.claude/skills/model-scout/SKILL.md` in the same change: its
role, the model and version, and where it is configured. The daily scout only
looks for alternatives to models on that list.

## The user's ear settles disputed transcripts

When transcripts or models disagree and the scores can't say who is right, when
asked to review transcription output, when told a transcript was bad, or when
the user is to listen to past audio for any reason (who said a line, whether a
voice is someone new), use the `listen-review` skill: build a short listening
set and let the user judge on its review page. Never hand-build a listening
page.
