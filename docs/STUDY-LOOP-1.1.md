# Study loop 1.1 — spec

The owner (an adult, demanding, time-poor learner) finds studying dull and stops after two
sessions. Three causes, all verified in code: the words are far below their level and cannot be
skipped cheaply; days 1–4 are 100% flip-and-self-grade; the reward layer and the example sentences
were written for children. 1.1 replaces the core loop. Target: this person uses it 14 days running.

Everything here works offline from the bundled packs. Nothing in this spec needs new content; the
content track (adult example sentences, topic tags) lands separately and this code must use a
second example when one exists.

## 1. Study style

`StudyPreferences.studyStyle`: `guided` (default for everyone, including existing users) or
`classic` (today's flip cards, kept as an option under 设置 ▸ 学习方式). Everything below describes
`guided`. `classic` keeps today's behaviour, minus the emoji on the rating buttons.

## 2. Placement (定级)

- A 2-minute adaptive check, offered at the end of onboarding and from 设置 and the 进度 tab
  ("重新定级"). Existing users see a one-time card inviting them to take it; it is never forced.
- Items: a headword of the active language, four Chinese meanings, plus "不认识". Staircase over
  CEFR bands A1→C1: start at A2, move up after two right, down after a miss or "不认识"; stop at 24
  items or when the band has settled. Words are sampled across the frequency range of each band.
- Result: the learner's band, and per band an estimated known share. Applying it:
  - `cefrFloor` = the first band where the known share is below ~80%; ceiling = floor + 1 (C1 max).
  - Words in bands below the floor are **known**: never introduced as new, counted in the
    vocabulary estimate. Choose the mechanism that fits the models and sync best (a per-language
    "known below band" marker is enough; do not create thousands of cards).
- In a session, "我认识" on a new word (one tap, always visible on a new word) marks that word
  known: it leaves the set, costs nothing, and the next new word takes its place.
- Vocabulary estimate (词汇量估计) for a language = Σ over bands (band size × known share from
  placement) for bands not being studied + words the learner has learned in the app (a card past
  the learning steps) + words marked known. One function, unit-tested, used everywhere.

## 3. Exercise formats

Append to `QuestionKind` (raw values are append-only):

- `contextGuess` — the example sentence with the headword emphasised; pick its meaning from four
  Chinese options. The format for a word's **first** appearance.
- `sentenceBuild` — the example's Chinese translation; rebuild the sentence from word tiles.
  English and French only (split on whitespace, 4–9 tokens, punctuation attached to its word).
  Never offered for Thai.
- `typed` gains progressive hints: first letter → length, at most two. A right answer given with a
  hint is graded Hard. The keyboard is ASCII with no autocorrection; a near miss (one letter off) is
  accepted as Hard and waits for "继续" so the right spelling can be read.
- `sentenceBuild` is submitted with "确定"; placing the last tile does not submit, and tiles stay
  removable until then.
- A listening item offers "现在不方便听": the item becomes a plain `multipleChoice`, nothing is
  graded, and the rest of the set has no listening items.

Selection in `guided` (no flips at all):

| card state | formats |
|---|---|
| new, first appearance | `contextGuess` |
| learning / relearning | `clozeChoose`, `multipleChoice`, `listenChoose` |
| review, interval < 21 d | those three + `typed` |
| review, interval ≥ 21 d | `typed`, `sentenceBuild`, `clozeChoose`, `listenChoose` |

Never the same format twice in a row when the next card allows another. A format falls back to
`multipleChoice` when it cannot be built (no voice, too few distractors, Thai, example too long).
When a sense has two examples, alternate between them by repetition count.

Grading (auto, never self-graded): wrong → Again. Choice formats: right → Good, right but slow
(> 8 s) → Hard; never Easy. `typed` / `sentenceBuild`: right, no hints, fast → Easy; right → Good;
with a hint or slow → Hard. A new word answered right in `contextGuess` goes to the learning step
like Good does today.

## 4. Sets

A session is a **set**, not an endless queue.

- 12 items by default (`setSize` 8 / 12 / 16 in settings), built up front:
  1. warm-up: the 2–3 due reviews with the highest retrievability;
  2. new words: up to `newPerSet` (default 4; 0 when the review backlog is large). With nothing
     due, up to half the set (floor(`setSize` / 2)), never more than `newPerSet` + 2. Each new word
     appears twice: `contextGuess`, then at least 4 items later in a learning format. Second
     appearances come in a different order from the first whenever the gap allows it;
  3. the rest: due reviews, lowest retrievability first;
  4. finish: a **speed round** when at least 8 learned words exist.
- With nothing due, a set is new words plus re-tests of today's words. A backlog never shows as a
  number on the study screen; sets take the most at-risk cards and leave the rest.
- Before the first item: one line, "这一组 12 题 · 约 2 分钟" (12 seconds an item). It waits for
  "开始", except after "再来一组", which goes straight in. A set built on launch or on coming back to
  the screen always waits.
- An intro, summary or resting screen from an earlier study day (the learner's day-start hour, not
  midnight) is replaced when the app comes back.
- The language cannot be switched while items or the speed round are on screen.
- Speed round: 45 seconds, "这个词是这个意思吗？" — a headword with a meaning that is right half the
  time, 对 / 不对 (equal in weight). Learned words only. Score = right answers − wrong answers,
  never below 0; the personal best per language is stored and shown. Each answer shows ✓ or ✗
  briefly. At the end, "时间到 · 得分 n" for a second. The first round waits on a "开始" screen; once
  a learner has started one, later rounds start by themselves with "跳过" still offered. It never
  changes scheduling.
- Feedback: right → the option turns green with a light haptic and the set advances by itself after
  ~0.8 s (tap to hold: the word panel shows and "继续" goes on). Wrong → error haptic (none for
  "不知道"), the right answer and a compact word panel (meaning, example, pronunciation), and "继续"
  to go on. With VoiceOver nothing advances by itself and the result is announced.
- End of set → summary (§5). "再来一组" starts another; "今天到这里" rests. A day counts for the
  streak when one set is finished. `dailyGoal` in reviews stays in the model for classic and for
  widgets; in guided the goal is one set.

## 5. Proof of progress

- Set summary: 新学 n 个词 · 正确率 · 用时 · 快答 n（最好 m）, then 词汇量估计 with today's change,
  and a bar for the current band ("B1 已掌握 37%"). 正确率 leaves out new words' first appearances
  ("—" when nothing else was answered). When today's change is 0, "n 个词学习中" takes its place;
  when the estimate is 0, the words in learning lead. The buttons wait 0.6 s before taking taps.
- 分享打卡: a quiet button on the summary, on the resting screen and in 今天's status card once a
  set is finished today. The poster is flat (cream, ink, blue; no Mochi, border or emoji): date,
  "连续 n 天" (or "今天完成 n 组" before a streak of two), today's sets, new words, reviews and
  accuracy ("—" under 5 answers, new words' first appearances left out), the estimate with today's
  gain, seven days and the QR code. Streak and days cover the account; the rest is the active
  language. The parent's sharing switch hides it. Classic keeps its goal card.
- A daily `ProgressSnapshot` (date, language, vocabulary estimate, learned count, accuracy per
  format, speed best). Day 7 and day 14 after the first guided set: a report comparing with day 1,
  reachable later from 进度.
- 进度 tab leads with the vocabulary estimate and the band bars.

## 6. Tone

- The study screen loses: the candy pill, combo banner and combo toasts, emoji on rating buttons,
  "麻薯想你啦"-style copy, particle bursts. Mochi stays as a small still figure in a corner and can
  be hidden (设置 ▸ 学习页显示麻薯). Candy, levels, stickers and badges keep working and stay on
  the 麻薯 / 收藏 pages.
- Copy is plain and adult: no 啦 / 哦, no exclamation marks, numbers over adjectives.
- The card shows the word's band ("B2") quietly beside the part of speech.

## 7. Plus

Words are free: every pack in every language, A1 to C1, introduces new words for everyone, and
placement applies its result with no entitlement check. A learner placed at B1 must never find
nothing to learn. Plus (one lifetime purchase, unchanged price) sells depth instead:

- 主题学习 — sets whose new words come from one topic (商务, 金融, 旅行, 餐酒 …), from `Entry.tags`.
- 进度报告 — the day-7 / day-14 comparisons and the per-format accuracy breakdown. The set summary,
  vocabulary estimate and band bars stay free.
- 记忆调节 and the 麻薯 Plus closet, as today.

Existing purchasers keep everything and gain the new features. A locked feature is shown, named and
explained once, never as an interruption inside a set.

## 8. Beginner track (入门模式) — planned for 1.2.0

Decided 2026-12-25 after the owner tried Thai: a new word's first appearance is a Thai sentence
in Thai script (`contextGuess`), and the first words are function words by frequency (ไม่, ครับ).
Someone who cannot read the script, or knows no word of the language, can do nothing with that.
French has the same fault in a milder form. English is left as it is.

**Who gets it.** A per-language flag on `LanguageProfile` (`isBeginner`). Set when the learner
picks 零基础 on the placement screen, which now opens with two choices: 零基础，从头学 (no quiz,
start at A1) and 学过一些，测一下 (the existing quiz). Default for a Thai or French profile with
no placement: beginner. English: never. Cleared automatically once 150 words are in review, or
by hand in 设置 ▸ 每一组.

**1. Teach before testing.** In the beginner track a new word first appears as a 认识卡
(`QuestionKind.introduce`, ungraded): the word, its reading (Thai: romanization with tone, e.g.
`mâi · 降`; French: IPA), audio played once on appear and on tap, the Chinese meaning, one short
example with its Chinese translation, the usage note. One button: 记住了. It is scheduled as
the first learning step, not as a correct answer, and is excluded from accuracy. The word's
second appearance in the set is the first real question.

**2. A ladder the learner can read.**

| state | formats (beginner track) |
|---|---|
| new | `introduce` |
| learning / relearning | `listenChoose` to a Chinese meaning, `multipleChoice` (word + reading → Chinese meaning) |
| review, interval < 21 d | those two + `clozeChoose` with the sentence's Chinese translation shown |
| review, interval ≥ 21 d | + `typed` (French only), + `sentenceBuild` (French only) |

`listenChoose` in the beginner track offers Chinese meanings as options, not target-language
words. Wherever a Thai word is shown as a prompt or an option, its romanization is shown under
it while 显示读音 is on (default on for Thai; the existing phonetics preference). Thai is never
typed and never built from tiles. French typing accepts a missing accent as 拼写接近.

**3. First words a beginner can use.** New words in the beginner track come in `introRank`
order where an entry has one, then by frequency. `introRank` is curated for the first 120 words
of `th_starter` and `fr_starter`: greetings and politeness, 我/你/他, yes/no, numbers 1–10,
eat/drink/go/want/have, common food, time words, question words. Function words that mean
nothing alone (particles, `de`) come after the learner has words to attach them to.

**4. Placement items** for Thai show the romanization and can be played aloud.

**Details settled in implementation.**

- The flag is stored as an optional choice (`beginnerChoice`); unset means "beginner until
  placement is taken". The placement screen writes it each time for Thai and French: 零基础 on;
  a quiz result off, or on when the result is A1.
- "150 words" means words past the learning steps (in review or relearning). The automatic
  switch-off happens once; turning the track on again by hand afterwards stays.
- The 认识卡 keeps the quiet 我认识 of §2 beside 记住了. Internally 记住了 starts the card's memory
  as a Good answer would, keeps it on the first learning step, and writes a review log whose
  previous phase is "new"; the day's answer and right-answer counts do not move.
- Where fewer than three words of the same part of speech can stand as wrong options (the first
  greetings), the beginner track takes any words.
- `introRank` also orders the daily new word, for guided style in the beginner track only.
  Classic study style is unchanged. The French pack has no entry for `un`, so its numbers start
  at `deux`.
- Romanization beside Thai words applies to guided sets (in or out of the track), the speed
  round and placement. The missing-accent rule applies to beginner French only.

**Not in 1.2.0.** A Thai script course (consonant classes, vowels, tone rules). The track above
teaches through sound and romanization with the script always visible beside them; reading the
script unaided is a separate course to design.

## Out of scope

Leaderboards, random rewards, new notifications, anything that needs a network at study time.
