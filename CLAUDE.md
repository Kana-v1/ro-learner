# Romanian audio course

Generating a 40-episode audio course from the textbook *Limba care ne unește,
nivelul I* (Chișinău, 2003) so I can actually retain vocabulary. Claude writes
the episode scripts, Azure Speech renders them, the result goes out as a
private podcast feed.

I am on chapter 31 of the book but starting the audio from chapter 1, to
consolidate what I half-know.

## Layout

```
builders/
  episode_kit.py         shared builder machinery + the checks
  build_episode_NN.py    one per episode, content only  ->  episodes/
tools/
  prep_book.py           raw pdftotext output  ->  data/
  render.py              episodes/*.json  ->  out/*.mp3 + .srt
  make_feed.py           out/*.mp3  ->  out/feed.xml
  make_lesson_pack.py    episodes + cached clips  ->  packs/*.rolesson for the app
  ingest_results.py      app results  ->  state.json "struggles" + a note back to the app
  make_review_sheet.py   data/spoken.json  ->  markdown for a native speaker
  list_voices.py         which Azure voices speak Romanian
  sample_voices.py       A/B a phrase across voices before committing
  pc_whisper.py          Whisper on the PC for the misses' recordings (own venv)
app/                     Vorbește, the iOS drill player (Swift, built on GitHub Actions)
lesson-audio-script/     the pedagogy skill
docs/                    episodes.md, app.md: read when their task comes up (below)

data/       book_fixed.txt, lessons.json, glossary.json, spoken.json
episodes/   generated scripts
packs/      .rolesson files for the app               (gitignored)
out/        rendered audio, subtitles, feed        (gitignored)
.cache/     synthesised segments keyed by content hash (gitignored)
.build/     ffmpeg scratch                          (gitignored)
```

## Commands

```bash
python3 tools/prep_book.py ~/path/rom_book_parsed.txt
python3 builders/build_episode_02.py
python3 tools/render.py episodes/episode_02.json          # --only 0:13 for a cheap trial
python3 tools/make_feed.py --base-url https://.../ro-a7f3c1
python3 tools/make_lesson_pack.py episodes/episode_06a.json   # app episode; --all for every rendered one
python3 tools/ingest_results.py                              # "Read my Romanian results" (see docs/app.md)
```

## Environment

```bash
export AZURE_SPEECH_KEY=...
export AZURE_SPEECH_REGION=westeurope
```

No ElevenLabs key — the account would not issue one, and Azure covers
everything. `render.py` still supports ElevenLabs per voice if that changes.

## Read before the task

- **Writing, building or re-cutting an episode** → `docs/episodes.md` (the
  pedagogy decisions: memory-first, ~6 new items, by-ear grammar, recaps,
  spoken layer, glue budget, spacing engine; source-text quirks) and the
  `lesson-audio-script` skill.
- **Anything under `app/`, or "Read my Romanian results"** → `docs/app.md`
  (the Vorbește app, sync through the data repo, ingest and struggles,
  recognition findings, CI builds).

## Rules for every session

- **Never rebuild an episode that is already rendered**: a rebuild re-runs
  `review_auto()` and changes the script under the rendered audio.
- Build episodes in `data/state.json` `sequence` order.
- Push only when the user says so; the repo is public, the data repo private.

## Constraints

**Azure free tier F0**: 500k characters a month, which covers the whole course,
but only ~20 requests a minute. `render.py` throttles to 3.2s between calls and
backs off 15s+ on a 429. A full episode takes ~15 minutes of wall time. The
character budget is not the binding constraint; the request rate is.

**Romanian has exactly two Azure neural voices**, `ro-RO-AlinaNeural` and
`ro-RO-EmilNeural`. Emil runs words together at full speed, so he carries
`rate_scale: 0.90`. A third character borrows Alina at `pitch: +12%`.

**The cache is keyed by provider, voice, rate and pitch.** Editing one line
re-synthesises one segment. Do not delete `.cache/` casually — it costs
characters and wall time to rebuild.

## Status

- Lessons 1–12 done; Lecția 13 in progress: 13A–13F built and rendered.
  Episodes are cut memory-first (~6 new items each, `part="a"`…), with a
  recap after every five lessons (05R, 10R/10S).
- The app loop works end to end: render → pack → data repo → app →
  results → `ingest_results.py` → struggles in the next builds.
- Episodes 1–4 predate the memory-first rebuild and are left as rendered.
- Hosting and RSS: `make_feed.py` written and tested, nothing uploaded.

## Next

1. Lecția 13 onwards, ~6 items an episode.
2. Grading of long sentences is too strict (two ending slips or one missing
   word = a miss): pending, after recognition. See the memory note on it.
3. Fix the lesson splitter and glossary parser.
4. Optionally backfill episodes 1–4 into memory-first episodes.
5. Upload `out/` to Cloudflare R2 under an unguessable path and subscribe in
   Pocket Casts.

## Conventions

- Comments explain why, not what
- Content stays in plain Python lists in the builders; never hand-write the JSON
- Every build runs the checks in `episode_kit.py` and fails loudly
- Do not commit `.cache/`, `.build/` or `out/`
