# The Vorbește app and the results loop

Read before changing anything under `app/`, before reading results ("Read my
Romanian results"), and before building episodes after an ingest. Moved out
of CLAUDE.md verbatim; CLAUDE.md keeps the pointer.

## The Vorbește app and the results loop

`app/` is an iOS app that plays an episode, stops as each drill cue ends,
listens, grades the words, speaks the verdict, then plays the episode's own
answer. Recognition (Settings → Recognition) defaults to **Whisper on the
phone** (`WhisperEngine.swift`, WhisperKit, OpenAI's large-v3 2024-09-30 model,
626 MB, downloaded from Settings): each recorded answer is transcribed with
the drill's answer as Whisper's prompt. Apple's recogniser runs alongside: it
decides when the answer is over, and it grades too: an answer counts if
**either** recogniser heard it right (`engine` = the one graded on, `other` =
the other's transcript and verdict), so `ingest_results.py` prints how often
each would have counted the same answers right. Every answer is recorded
(16 kHz AAC, `audio` on the attempt, playable in Results; the last 10 sessions
stay on the phone). The recordings of problem drills (a miss, a correction,
the two recognisers disagreeing) go up to the data repo's
`recordings/<session key>/`, one commit per session; listen to them, or run
Whisper on them on the PC, before blaming the learner or the recogniser.
Sessions also carry `activeSeconds`: time practising, answers included,
pauses not. Apple's own
custom language models were tried and cannot work for Romanian: iOS reports
no Romanian pronunciation data and refuses to build one. Each listen ends
with `endAudio()` and the *final* result: partial results trail the audio, and
cancelling (as it once did) lost exactly the last or only word ("La" for larg,
nothing for mic). A loudness meter on the mic measures silence from the voice
and records per attempt whether a voice was heard (`voiced`); the ingest
counts a voiced no-answer as "unheard" — the recogniser's miss, not a struggle. `Grader.swift` has three
verdicts: **right** (every word of the answer or of an `accept=` alternative),
**almost** (only a small word — un, o, niște, e — missing or swapped, or one
word with the right stem but a different ending, judged relative to word
length; or an `almost=` phrasing): the fix is shown and there is no retry;
**not quite** (a content word missing or different): an immediate second try.
Diacritics are folded, dropped subject pronouns are fine, `e` = `este`.
An answer ending in "nu știu" is a pass: no retry, no miss tone or spoken
verdict, straight to the answer.
The grader also absorbs how recognisers format things: digits for numbers
("3" = trei), clock times ("9:30" = nouă și jumătate), "RON" for lei, two
words run into one ("copiilor" = copiii lor), and a dropped de/la/în/pe/cu/și.
Check a session's misses for new formatting patterns before blaming the learner.

**When writing drills, give the grader the alternatives only you know:**
`ep.drill(cue, answer, voice, accept=[...], almost=[...])` — `accept` for other
fully correct phrasings (word order, a synonym the chapter teaches), `almost`
for ones a listener would understand but the lesson should correct. Don't list
what the rules already cover (articles, pronouns, e/este, endings). Misses come back once more at the end. It works from a pocket: a
chime for "your turn", spoken verdicts, headphone next/previous = next/previous
drill. It resumes where it stopped.

- **Episodes for the app** are `.rolesson` files from `make_lesson_pack.py`
  (sample-exact audio + the prompt/answer marks from the episode JSON). Pack
  after rendering: `python3 tools/make_lesson_pack.py episodes/episode_06c.json`.
- **Sync = a private GitHub repo** (`Kana-v1/ro-learner-data`, cloned next to
  this project as `../ro-learner-data`; see its README and `tools/data_repo.py`).
  Episodes go up as assets of its release `episodes` (the app downloads new or
  updated ones on opening, not ones it already has); the app uploads each
  finished session to `results/`, its log to `logs/vorbeste-log.txt` on every
  sync; notes go to `notes/`. The app keeps its token in the Keychain (Settings →
  GitHub sync). Private because results hold transcripts of the user's speech.
  **`tools/render.py` packs every full render and uploads it**, so rendering an
  episode is all it takes for it to reach the phone. Uploads run at the PC's
  upload speed, ~30 s per episode. The iCloud folder (`tools/sync_folder.py`,
  gitignored `sync_folder.txt`) is the fallback only: iCloud uploads and
  downloads when it chooses (results sat on the phone >10 min), and Google Drive
  can't be used at all (its app won't let other apps open its folders).
- **The app's log** is in the data repo, `logs/vorbeste-log.txt` (`git -C
  ../ro-learner-data pull` first): drills, recognition, audio routes, AirPods
  commands, position saves. Read it before guessing at a device-side bug.
- **When the user says "Read my Romanian results":** run
  `python3 tools/ingest_results.py` (pulls the data repo and reads its
  `results/`; `--results-dir` for anywhere else). It archives sessions under `data/results/`
  (gitignored: transcripts of the user's speech), writes the drills still wrong
  into `state.json` `struggles`, and prints a summary. Analyse it — patterns
  (endings, agreement, a word that never sticks) matter more than single misses
  — then send a short plain-English report back with
  `python3 tools/ingest_results.py --note "…"`; it is pushed to the data repo's
  `notes/` and the app shows it and marks those sessions analysed.
  Before counting, it re-hears the misses' recordings with Whisper on the PC
  (`tools/pc_whisper.py`, in the gitignored `.venv-whisper`; GPU, ~1 min for
  150): a miss the PC hears right is the phone mishearing, not a struggle
  (50 of 154 misses through 13F). Without the venv it says so and skips it.
- **`review_auto()` puts struggles first** (up to 4, most missed first, only
  from episodes before the one being built), then the +1/+3/+7/+16 schedule.
  So building the next episodes after an ingest is what adapts the course.
  Struggles are keyed by the answer itself, so getting it right anywhere later
  (another episode's review included) clears it. Each build records which
  struggles it asks (`struggles_used`), and later episodes skip those and take
  the next ones down the list; the record resets when new sessions are ingested.
  A review also skips misses the same episode already asks in its own drills.
  Never rebuild an episode that is already rendered: a rebuild re-runs
  `review_auto()` and changes the script under the rendered audio.
- **Stubborn misses are heard before they're asked.** (From the feedback
  after 11D: "after 6 times it's obvious I don't remember floor and
  ceiling".) A miss asked cold again and again only rehearses the failure,
  so from `STUBBORN_MISSES` (3) misses on, `review_auto()` plays the answer
  first and asks for it at the end of the block. When a miss is a long
  sentence whose words were never taught as words (4A's "Aceasta e o podea,
  iar acesta e un tavan"), re-teach the words with `ep.relearn()` (like
  `new_item()`, outside the new-item cap, back on the spacing schedule) in
  an episode where they fit, then the halves, then the sentence.
  `build_episode_11g.py` does this.
- **When results show a lesson wasn't held** (first-time-right well under
  half), build a repair episode before moving on: no new items, the missed
  answers verbatim, each weak word on an expanding ladder, the error patterns
  (agreement, plurals, articles) drilled as pairs. `build_episode_06g.py` is
  the model.
- **Feedback notes:** the app's feedback button (player menu, with the drill
  on screen and the last three answered; or the home screen) saves a note that
  syncs to the data repo's `feedback/`. `ingest_results.py` prints new ones and
  keeps them in `data/feedback/` (gitignored). Read them with the results.
- **Episode states:** a finished episode is done, whatever its score — the
  learner does not replay for a number; misses return through reviews. "Finish
  now" in the player menu ends an episode early and saves it as finished.
- **Building the app:** pushing changes under `app/` triggers
  `.github/workflows/ios.yml` on a GitHub macOS runner; the unsigned `.ipa` is
  the `RoLearner-ipa` artifact (`gh run download`). The user installs it with
  Sideloadly (free Apple ID, refresh every 7 days). No Mac here, so the CI build
  is the compiler: read its log with `gh run view --log-failed`. The bundle id
  stays `io.github.kanav1.rolearner` so installs update in place. Swift 5
  language mode on purpose.
- **Repo is public** (Kana-v1/ro-learner). The book's raw files, rendered audio,
  packs and results are gitignored; the builders do quote the book. Push only
  when the user says so.

## Recognition findings

**Whisper on the phone underperforms (tested 2026-12-03).** On the 160
recordings of 12B–12D, the same model (large-v3 2024-09-30, same prompt) got
71 right on a PC (faster-whisper, fp16) but 33 on the phone (WhisperKit,
626 MB compressed). An on-phone test screen (removed afterwards; in git
history as `WhisperTest.swift`) compared models on the phone itself. Tried and rejected on the PC
(385 recordings): trimming silence (182 vs 183 right, no gain) and a
"Română: " prompt prefix (92: Whisper writes the prefix as the answer).
NVIDIA Parakeet/Canary were tested too and fail outright on short learner
answers (no prompt, no language lock for Parakeet) — not worth revisiting.

On the phone itself (150 answers from 13D–13F): the
626 MB model got 53 right at 1.1 s an answer, the 2023 large-v3 947 MB 34 at
2.6 s (and the phone ran hot), and the full 1.6 GB model is killed by iOS
while loading — more memory than an app gets. So 626 MB stays, and the PC's
extra accuracy is used after the fact: `ingest_results.py` re-hears the
misses (see above).
Apple's iOS 26 `SpeechTranscriber` (its newer on-device model) does not
support Romanian: checked on the phone, 2026-12-03.
