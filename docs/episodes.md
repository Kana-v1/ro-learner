# Writing and building episodes

Read before writing, building or re-cutting an episode, or touching the
book parsers. Moved out of CLAUDE.md verbatim; CLAUDE.md keeps the pointer.

## Decisions already made

**Memory-first, not coverage-first (the 2026-09 rebuild).** The original design
sized each episode to a textbook chapter — sixteen-plus new items in one sitting
— and retention was near zero: a word heard once inside a pile of similar words
cannot be produced. The rule now is at most ~6 new items per episode (the build
fails above 8), with the majority of every episode spent on retrieval, not new
material. Episode size is set by memory load, not by the chapter. This overturns
three earlier decisions below (chapter-coupled splitting, whole-sentence-only
drills) — they are kept, struck through in spirit, only as history. Episodes 1–4
predate the rebuild and are left as rendered; their vocabulary is seeded into
`state.json` so the spacing engine spirals it back into episodes 5+ without
re-rendering them. Backfilling 1–4 into memory-first episodes is optional and
not yet done.

**Pedagogy lives in the `lesson-audio-script` skill.** Read it before writing
an episode. It covers scene design, drill construction, length budgets, L1
share and spacing. The single most important rule: choose a scene where
repetition of the target structure is *realistic* (a roll call, a registration
desk, someone being shown round an office), so the pedagogical repetition
sounds like a person doing their job.

**Target variety is Bucharest Romanian, polite-neutral register.** Colleagues,
shops, strangers. Exclude Moldovan and Transylvanian regionalisms (`no` as a
filler, `servus`) and anything below neutral (`bă`, `mă`, `mișto`, `gen`).
This matters because the textbook itself is Moldovan.

**L1 is English.** The book's own back glossary is trilingual
(Romanian–Russian–English), so English glosses come from the book rather than
from a fresh translation. `data/glossary.json` carries both.

**Every episode carries a spoken-register layer.** The book is 25 years old and
teaches correct rather than spoken Romanian. Each episode ends with a section
contrasting the two: `este` vs `e`, dropped final `-l` (`domnu'`, `birou'`),
fillers (`păi`, `deci`), and phrases the book omits entirely (`Îmi pare bine`,
`Mulțumesc`, `Cu ce vă ocupați?`). Items live in `data/spoken.json`, keyed by
lesson, each with a confidence flag.

**The spoken layer of episode N becomes ordinary speech in the dialogue of
episode N+1.** Not re-taught, just used. Episode 2's dialogue already does this
with `domnu'`, `e`, `deci` and `Îmi pare bine`.

**Colloquial usage is the least reliable part of this project.** A grammar slip
is forgivable; a misused register marker is not. Everything in `spoken.json`
goes to a native speaker for review in one batch at the end, via
`make_review_sheet.py`. Do not treat these items as settled.

**Dialogue uses pro-drop, drills use full forms.** Romanian drops subject
pronouns; the textbook spells them all out to make them visible. Dialogue
models real speech, drill practises the full paradigm, and the narrator points
out the difference.

**Glue budget: at most four items per episode** from outside the chapter's word
list, delivered as whole chunks with no grammatical analysis. The build fails
if this is exceeded.

**Grade the recall; reach whole sentences, don't start there.** *(Revised in the
rebuild — supersedes the old "drill every new word inside whole sentences"
rule.)* Asking for a full sentence on an item's first retrieval fails when the
word itself is not yet retrievable, and rehearsing that failure is what the old
episodes did. Instead: introduce an item, retrieve the bare word from an English
cue seconds later (`ep.new_item()` does both, plus registers it for review),
and only once the words are held ask for them assembled into whole sentences.
Each new item still ends up in several whole sentences across different frames;
it just is not the first thing asked. Lengthen with more retrieval, never new
material.

**A recap episode after every five lessons.** A generalization episode with no
new vocabulary — pure retrieval across the block, organised by grammar thread
and communicative function, mirroring the textbook's own RECAPITULARE section.
It weaves the block into one cold-open dialogue and a closing self-introduction.
Named with `part="r"` (`episode_05r`, `episode_10r`, …) so it sorts after the
block's last episode; `REQUIRED` is a spread of anchor items, a few per lesson,
so the coverage check proves it touched all five. Follow `build_episode_05r.py`.
"Every five lessons" tracks the book, not the raw episode count (lessons split
into one or two episodes each). From 10R on, a recap drills the learner's own
misses for the block (`recap_kit.py` reads state.json "struggles" at build
time), grouped by pattern with a by-ear reminder before each group; when there
are many, the recap is two parts (10R nouns and describing words, 10S verbs and
a closing self-introduction).

**Recall pauses are proportional to the answer.** `recall_pause()` in
`episode_kit.py` sizes the production silence from the answer's word count —
~2.5 s for one word up to a 9 s ceiling — because a flat pause is always wrong
for one length or the other, and the learner is producing aloud on the move.
`drill()` uses it by default; pass an explicit pause only for a deliberate
exception. Retune via the formula's constants, then re-build and re-render — the
pause lives in silence clips, so the audio cache is untouched and only the gaps
change. `build_episode_01.py` carries its own inline constants and is left as-is
(see Known inconsistency); episodes 5A–5E predate the proportional pause and
will pick it up on their next rebuild+render at no cache cost.

**The English narrator never speaks Romanian.** A learner cannot parse Romanian
in an English accent, so every Romanian word or phrase heard comes from a
Romanian voice. Grammar and paradigms are set up in English then spoken by the
Romanian voice via `ep.example(setup_en, romanian, voice)`; never quote Romanian
inside a `narr()` segment. The sign-off (`Pe curând!`) is a Romanian-voice
segment, not narrator text. The build warns and fails on diacritic-bearing
Romanian left in an English-voice segment — a backstop, not a substitute for
writing it right (it cannot catch diacritic-free Romanian like `am un frate`).

**Explain the rule, not just the forms — even where the book doesn't — but
by ear.** (From the learner's feedback after 8B: "the endings of the verbs
will be different for different verbs; the book doesn't explain it." Then,
on 8D's first attempt: "this rules explanation is rather bad" — too long and
abstract, unclear in places, and the narrator trying to say endings.) So:
- the Romanian voice says every form, always inside a whole word; the
  narrator never imitates an ending ("uh", "uhm", "ats" are banned) and never
  spells one out;
- pattern first: three or four real forms side by side, then one short
  sentence naming what's the same — no stretch of English longer than two
  sentences, no grammar terms (stem, infinitive, conjugation group);
- one point at a time, each followed at once by the learner building a form
  they haven't heard;
- say plainly what can't be worked out ("you can't tell which verbs do this —
  learn each one by its I-form") instead of an over-general rule.
`build_episode_09a.py` is the model (the -ez verbs against last lesson's).

**Never a run of forms in one breath.** (From the feedback on 10R: "how am I
supposed to learn all these 5 forms when they're spelled one after
another".) A Romanian segment that strings four or six forms together is heard
once and gone. A new form is heard alone, inside a short sentence, recalled
bare, used in a sentence — and only then is the next one heard; afterwards the
forms are drilled out of order, never as a table. Two forms side by side for a
contrast (`Lucrez. Pot lucra.`) are the limit. `build_episode_11a.py` is the
model for a verb whose sound changes (văd, vezi, vede). Results through 10S
also show sentences over four or five words collapsing, so new drill sentences
stay short until the words are held.

**No between-episodes tasks.** Episodes end on a short sign-off, not homework —
the learner listens on the move and will not do a "before next time" exercise.
All producing happens inside the drills. (Episodes 1–5 still carry the old
closing tasks; harmless, replaced on rebuild.)

**Spaced review is now an engine, not hand-picking (`data/state.json`).** Each
episode registers its new items on emit; `ep.review_auto()` pulls whatever is
due on the +1/+3/+7/+16 schedule, oldest gap first, capped ~7. Due-ness is a
pure function of the `sequence` list and intervals, so builds only read the
schedule and append their own items — build episodes in `sequence` order so an
item is registered before the episode that reviews it. Prior episodes 1–4 were
seeded from their own validated drill answers. The old hand-picked `ep.review([
…])` still exists for one-offs but new episodes use `review_auto()`.

## Source text quirks

The PDF used a legacy Romanian font and `pdftotext` mapped the glyphs onto
unrelated Latin-1 codepoints: `ã`→`ă`, `þ`→`ț`, `º`→`ș`, plus cedilla forms
that need normalising to comma forms. `prep_book.py` repairs ~20k characters.
Always work from `data/book_fixed.txt`, never the raw file.

Two parsers are incomplete and worth fixing before generating in bulk:

- lesson splitting finds 18 of 40 chapters (running headers are inconsistent)
- the glossary parser recovers ~85% of entries; two-column bleed loses the rest
  and occasionally assigns an entry to the wrong lesson

Because of that, take each chapter's vocabulary from the chapter's own
`VOCABULAR` block in `book_fixed.txt` and use the glossary only for glosses.

A chapter is now cut into as many episodes as its item count needs at ~6 new
items each, not one or two — a 30-item chapter is roughly five episodes. Take
the count from the chapter's own VOCABULAR block (the glossary parser's count is
unreliable; it flagged 2, 8, 9, 11, 14, 21, 27 but missed others — chapter 3 is
32 items, chapter 4 is 36). Episodes run short (10–14 min); that is intended.

**Splitting a chapter (memory-first).** Pass `part="a"`/`"b"`/`"c"`… to
`Episode` — the letter only changes the output filename (`episode_05c.json`) and
rides along in the JSON as `part`; `number` stays the lesson integer. `render.py`
and `make_feed.py` read `part` to name outputs and keep feed guids unique. Cut
along memory load first (~6 items a part), grouping items that share a grammar
point where it falls out naturally — Lecția 5's article and clothes spread
across 5A–5E rather than the old two grammar-halves. Give the concluding part
the book's synthesis text and proverb, by which point all the chapter's words
are taught. (History: Lecția 3 was split 3A/3B along grammar points under the
old coverage-first rule; those episodes are left as they are.)

## Known inconsistency

`build_episode_01.py` predates `episode_kit.py` and carries its own copy of the
helpers and checks inline. It works and is left alone deliberately. Every
builder from episode 2 onwards imports the kit — follow `build_episode_02.py`,
not episode 1, when writing a new one. Episode 1 is still useful to read for
its content and pacing.
