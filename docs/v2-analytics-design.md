# v2 — From Description to Analysis

A post-launch design doc for the next phase. v1 ships as a grounded
description pipeline: every figure traces to data, no LLM-as-judge, four
verified prose layers. The v2 question is whether the system *says
anything analytical* about a day or week beyond "here's what scored
highest."

The honest answer in v1: no. The v2 plan: make it say something.

---

## 1. The problem v1 exhibits, observed 2026-06-01

Across the 11-day launch dataset, 10 of 11 daily synthesis paragraphs
open with "liquidity withdrawal" or "evaporation" framing. The earlier
formulaic pattern was "regime shift" (6 of 11 — fixed via the v15 catalog
refactor + v14 synth lede rule). The replacement is the same shape:
a single template phrasing applied across a heterogeneous set of days.

The root cause is structural, not stylistic. The current score
formulas across the nine scorers produce wildly different score
distributions:

| Scorer | Avg score (11-day) | Max score | Score formula |
|---|---|---|---|
| **liquidity_withdrawal** | **20,282** | **42,000** | `log10(deletes) × deletes` (unbounded) |
| post_cancel_cluster | 2,092 | 9,148 | `log10(shares) × cluster_count` |
| iceberg | 164 | 1,383 | `log10(shares) × fill_count` |
| layering | 257 | 827 | `log10(shares) × distinct_levels` |
| time_in_book_drift | 75 | 553 | `drift_x` (capped magnitude) |
| volume_deviation | 19 | 92 | `deviation_x` (capped) |
| sweep | 7 | 8 | `log10($) + log10(levels)` |
| large_trade | 7 | 8 | `log10($notional)` |
| halt | 4 | 4 | `log10(duration_seconds + 1)` |

liquidity_withdrawal is two orders of magnitude higher than the next
scorer. The model is then fed events score-ordered within session
phases. Every day's top events are liquidity withdrawals by
mathematical construction. The synthesis prompt asks the model to
identify the day's themes; the model leads with what it sees first;
the first thing is always a 30,000+-score liquidity withdrawal.

This is the same class of bug as the regime-shift cascade. We replaced
one formulaic lede source with another by fixing the symptom (synthesis
prompt example) without fixing the upstream selection bias (score-
formula magnitude difference).

A prompt rule cannot fix it. The model is following its instructions —
read the highest-scored events first, identify the dominant pattern,
write a journalist-style lede. The instructions are correct. The input
is biased.

---

## 2. What "description" is doing in v1, and what "analysis" would do instead

v1 produces:

  > "A series of rapid liquidity withdrawals across major ETFs like TQQQ
  > and IWM dominated the early session, stripping significant displayed
  > depth just as aggressive sweep orders began consuming remaining book
  > lines on NVDA and AMZN."

This is a **grounded restatement** of the day's highest-scored events.
Every claim verifies. The prose is journalist-register. But it is not
analysis. It does not:

- Compare today to a baseline distribution.
- Identify what is anomalous vs typical for this market.
- Classify the day's pattern against a taxonomy.
- Surface cross-scorer or cross-symbol correlations.
- Make a falsifiable claim that distinguishes this day from yesterday.

A reader who sees 11 consecutive paragraphs that all open with
"liquidity withdrawal dominated" learns less from the 11th than from
the 1st. The system has produced no information beyond the first day's
prose; the variation across days is restatement, not analytical
distinction.

What analytical synthesis would look like, written by hand against the
data we already have:

| Today's signal | Analytical statement |
|---|---|
| LW count 25; trailing 2-week mean 19 | "Today's liquidity-withdrawal volume ran 32% above its trailing 2-week distribution (z = 1.4), concentrated on leveraged ETFs (TQQQ + IWM together accounted for 11 of 25)" |
| LW concentration: 60% of day's events in opening hour vs baseline 28% | "Withdrawals clustered in the opening 60 minutes — 60% of the day's total against a baseline of 28% — a time-of-day shift in distribution, not a magnitude shift" |
| Cross-scorer correlation: layering precedes LW on QQQ at 09:31 / 10:02 / 10:47 | "Layering events on QQQ preceded liquidity withdrawals on the same symbol within ±90 seconds on 3 of 4 occurrences — the same anticipatory pattern observed on AMD on 05-13" |
| Pattern classification on today's withdrawals: median duration 11s, 2-sided rate 83%, recovery 87% | "Today's withdrawals are Type B (sustained, two-sided, high recovery) — distinct from Type A (algorithmic flickering, sub-50ms gaps, lower recovery) which dominated 05-11" |
| AND yesterday's prose said similar things | "...continuing the second-day pattern after Wednesday's TQQQ-led sequence" |

These statements have the same property as v1's prose (every figure
grounded), but they say *something the data wasn't already saying on its
own*. The system is *deriving*, not *restating*.

---

## 3. What needs to change, by layer

The v1 architecture has the compute layer for analysis — `Analytics.java`
already implements OFI, slippage, reversion, Fano burstiness,
self-excitation, robust-z, percentile rank, CUSUM, Hawkes-style branching,
Kyle's λ, VPIN. None of these reach the synthesis prompt. The gap is
plumbing + prompt design, not new math.

### 3.1 Score-formula rebalance (DETECT layer)

No scorer should dominate the day's top events by 100×. Options:

- **Cap each scorer's output score** at a normalized scale (e.g. each
  scorer's score is divided by its trailing 30-day 95th percentile, so
  scores across scorers live on the same [0, 1+] axis).
- **Rank-mix** at selection: instead of within-scorer top-N, take the
  top-K of the unioned rank across all scorers — but only after
  normalizing each scorer's score against its own distribution.
- **Hard floor enforcement**: the existing per-scorer floor (3) is
  insufficient when LW provides 30 events at scores of 20,000+ while
  halts provide 5 events at scores of 4. The model never sees the halts
  as significant. Cross-scorer normalization fixes this.

The selection layer's job is to surface the day's heterogeneity, not to
hand the model a uniform diet of one scorer type.

### 3.2 Distribution stats in `data_table` (DESCRIBE → SYNTHESIZE bridge)

Augment `DailyDataTableBuilder` with a `day_anomalies` section computed
purely by SQL against `BaselineProvider`:

```json
"day_anomalies": {
  "per_scorer_z_score": {
    "liquidity_withdrawal": 1.4,
    "halt": -0.6,
    "sweep": 0.2,
    ...
  },
  "session_phase_distribution": {
    "opening_minutes": 60,   // % of day's events
    "midday": 18,
    "closing_minutes": 22
  },
  "baseline_phase_distribution": {
    "opening_minutes": 28,
    "midday": 47,
    "closing_minutes": 25
  },
  "concentration_top3_symbols": 0.31,    // HHI on per-symbol activity
  "baseline_concentration": 0.18,
  "dominant_scorer_persistence": {
    "current": "liquidity_withdrawal",
    "consecutive_days": 2
  }
}
```

These are all SQL queries against existing tables + the
`daily_volume_by_symbol` cagg + the `daily_lifetime_by_symbol` table. No
new compute infrastructure required. The output is a few KB of structured
analytical signal per day.

### 3.3 Synthesis prompt rewrite (SYNTHESIZE)

Replace the current "here are 30 events score-ordered, identify themes"
prompt with an analytical brief:

```
INPUT to synthesis:
  - day_anomalies block (z-scores, distribution shifts, concentration)
  - 5–10 specific events that exemplify the anomalies (selected by code,
    not by the model)
  - per-event description prose for those exemplar events

INSTRUCTION:
  "Identify what makes today different from a typical day in this
   market. Use the day_anomalies block to find the analytical thesis.
   Then ground that thesis in the exemplar events. Do not list events.
   Do not start with 'liquidity withdrawal dominated' or any other
   formulaic pattern. Lead with the most surprising statistical signal
   today's data carries vs its baseline."
```

This is a structurally different ask. The model is no longer "describing
the day"; it is "explaining what today's data reveals against a baseline
distribution it was given."

The verifier discipline transfers cleanly. Every z-score, percentage, and
event reference in the prose must trace to the `day_anomalies` block or
the supplied per-event interpretations. The existing `SynthesisVerifier`
can be extended to validate against this richer input set without losing
its grounding property.

### 3.4 Pattern catalog with classification (DESCRIBE enrichment)

Today the catalog (`com.longexposure.narration.Catalog`) describes each
scorer's mechanism + documented drivers. v2 extends it to classify
individual events into archetypes within each scorer:

- **Liquidity withdrawal archetypes:**
  - Type A: algorithmic quote churn (median lifetime < 50ms, recovery > 90%, sub-second duration)
  - Type B: sustained two-sided pullback (duration > 5s, two-sided > 80%, recovery 70–90%)
  - Type C: flight (duration > 5s, recovery < 50%, often pre-news)
  - Type D: one-sided directional (single side > 95% of cancels, often pre-trade)

Classification is a code-side computation against the event's breakdown
+ enrichment. The class label feeds into both the per-event prose (which
already mentions the class via `withdrawal_side_class` etc.) and the
synthesis input ("today's withdrawals were 70% Type B, 20% Type A, 10%
Type D — distinct from 05-11's distribution of 40/30/30").

Pattern decomposition is what makes the synthesis able to say "today's
withdrawals look like 05-13's, not 05-11's" instead of "today had lots of
withdrawals."

### 3.5 Cross-scorer / cross-symbol correlation (SYNTHESIZE input)

The data layer already supports this — `EnrichAnalyticsActivity` walks
the day's selected_events. A new pass computes:

- **Lead-lag matrix per (symbol, scorer)**: for each event of type A on
  symbol X, count how often an event of type B fires on symbol Y within
  ±60 seconds. Surface significant lead-lag relationships.
- **Sympathy clusters**: when AMD has layering, which other tickers had
  layering within ±5 minutes? Identify recurring symbol groups via
  Jaccard similarity over the day's event-symbol mapping.
- **Sector clustering**: requires sector classification on the `symbols`
  table (post-launch backlog item — Round 9 candidate already documented).

The output is structured signal the synthesis prompt can reference:
"Today's layering on AMD at 09:31 and INTC at 09:33 occurred within the
same 2-minute window as a layering burst on the SOXX semiconductor ETF,
the same intra-sector co-occurrence pattern we observed on 05-13."

### 3.6 Real regime detection at the weekly layer

The current `time_in_book_drift` scorer detects single-day deviations. It
fires when today's average lifetime is N× the trailing median. We
explicitly documented in interpret-v16 that this is NOT regime change —
it's a day-level anomaly.

Real regime detection at the weekly layer would do:

- **CUSUM on event-type mix**: rolling sum of deviations from the
  baseline event distribution. Multi-week sustained departure triggers a
  regime-change candidate.
- **Hidden Markov model on per-symbol activity vectors**: cluster days
  into latent regimes, identify regime-transition weeks.
- **Change-point detection on per-scorer time series**: PELT or Bayesian
  online change-point detection on weekly event counts per scorer.

These compute at the weekly aggregator and feed an "is this a
regime-change week?" structured signal into AggregateWeek's input. When
the signal fires, the weekly prose has actual evidence to call a regime
shift. When it doesn't, the prose stays at week-over-week trend
description.

The math is in `Analytics.changePoint*` (CUSUM is already implemented).
It's not wired into the aggregator.

---

## 4. Implementation phases

A reasonable v2 roadmap, in order of decreasing value-per-hour:

### Phase 1 — Score-formula rebalance + selection normalization

Single biggest impact. Without this, every other v2 change still gets fed
LW-dominated event lists.

Concrete steps:
1. Add `score_normalized_pct_rank` column to `scored_events` populated by
   the existing `ScoreEventsActivity`, computed per-scorer against the
   trailing 30-day distribution from a new
   `daily_scorer_score_baselines` table.
2. `SelectTopEventsActivity` ranks by `score_normalized_pct_rank`
   instead of raw `score`. Cross-scorer top-N selection now sees a fair
   competition.
3. Per-scorer floor + ceiling stay as a safety net but no longer carry
   the heterogeneity-preservation burden.

Estimated effort: half a day code + one re-Score run on the launch
dataset to backfill normalized ranks. Validate by re-running synthesis on
05-08 and checking whether the lede still leads with LW.

### Phase 2 — `day_anomalies` block in data_table

Pure SQL, no LLM. Adds analytical signal to the existing structured tier.

1. Extend `DailyDataTableBuilder` with the queries listed in Section 3.2.
2. Render the new block above the existing `executive_summary` in the
   public view ("Today vs trailing baseline" section).
3. Frontend exposes the block in the day view sidebar.

Estimated effort: ~1 day code + frontend.

### Phase 3 — Synthesis prompt rewrite + new verifier

Once Phase 1 + 2 land, the input shape changes; the prompt has to change
with it.

1. Synthesis activity now reads `day_anomalies` + exemplar events
   (selected code-side from the anomaly drivers).
2. New prompt asks for analytical claim + grounding, not event
   description.
3. SynthesisVerifier extended to validate claims against the
   `day_anomalies` haystack in addition to the event-text haystack.

Estimated effort: ~1 day prompt + verifier work + one full 11-day
re-synthesis run to evaluate.

### Phase 4 — Pattern catalog classification

Per-scorer archetype classification for the LW, post-cancel, layering,
iceberg scorers. Halt and large_trade are more uniform and may not need
classification.

1. Extend `Catalog.Entry` with an `archetypes` list and a classifier
   function pointer.
2. `EnrichAnalyticsActivity` adds an `archetype` field to each event's
   breakdown.
3. SynthesisVerifier accepts archetype labels as grounded vocabulary.

Estimated effort: ~2 days, including the design work for each scorer's
archetypes.

### Phase 5 — Cross-scorer + cross-symbol correlation

Genuinely new analytical signal. Requires sector classification on the
symbols table.

1. Sector classification (already a Round 9 backlog item — see
   `docs/todo.md` cross-symbol context expansion).
2. New `EventCorrelationActivity` runs over the day's selected events,
   computes lead-lag + sympathy clusters.
3. Output feeds synthesis prompt as structured cross-event signal.

Estimated effort: ~1 week including the sector classification work.

### Phase 6 — Weekly regime detection

The capstone analytical layer. Requires Phase 1–5 to be useful (regime
detection on a biased input is meaningless).

1. Wire `Analytics.cusumChangePoint()` into `AggregateWeekActivity`.
2. Add HMM-based regime classification over rolling 8-week windows.
3. Output regime-state signal into weekly aggregator prompt.

Estimated effort: ~1 week including the validation methodology (no
ground truth for "true" regime changes, so this requires careful
out-of-sample design).

---

## 5. What to measure to know v2 works

The v1 quality bar was the verifier pass rate. That's necessary but not
sufficient for v2. New metrics:

| Metric | v1 baseline | v2 target |
|---|---|---|
| Synthesis ledes opening with same phrase across days | 10 of 11 (91%) | < 4 of 11 (< 40%) |
| Analytical claims per synthesis paragraph | ~0 (claims are restatements) | ≥ 2 distinguishable claims |
| Claims grounded against day_anomalies block | n/a (block doesn't exist) | 100% |
| Reader can distinguish two consecutive days from prose alone | low | high (blind comparison test) |
| Cross-symbol claims in synthesis | 0 | varies by day (some have, some don't) |
| Pattern-archetype references in per-event prose | 0 | ~50% (when archetype is clear) |

The "reader can distinguish" metric matters more than the others. It's
the closest proxy for "is the system actually saying something." A
blind-comparison evaluation: show a reader two days' prose with dates
removed and ask which day was which based on the prose. v1 fails this
test for any two days that are both LW-dominant (most of them).

---

## 6. What stays the same

The v1 architecture decisions hold:

- **Verifier moat.** Every figure traces to data. v2 extends the haystack
  (day_anomalies block, archetype labels, cross-symbol relationships) but
  does not weaken the grounding discipline.
- **Pure-code rubric, no LLM-as-judge.** Verifier remains deterministic.
- **Pre-computed enrichment, no per-event RAG.** Cross-scorer
  correlations are computed code-side; the LLM receives them, doesn't
  fetch them.
- **Content-addressed activity skip.** Event hashes and content hashes
  invalidate appropriately when inputs change. No mechanism change.
- **The structured tier is the count surface.** Every count is computed
  by SQL; the LLM is never asked to enumerate. v2 reinforces this — the
  `day_anomalies` block IS the count surface for the analytical claims.

The lesson from the v15 holistic refactor stands: replace prose templates
with structured data, trim DO/DON'T lists, trust the model's journalism
training. v2 extends the structured-data side; the prose side stays
restrained.

---

## 7. What does NOT belong in v2

Worth being explicit so the scope stays sharp:

- **LLM-side tool calls.** The model doesn't get to query the database.
  All data reaches it through the pre-computed input.
- **Real-time streaming.** The product cadence is daily. SSE is a v1.5
  consideration (see `docs/todo.md` post-launch backlog item 6), not v2.
- **Per-event ML model.** No XGBoost regressor on event significance. The
  scorer formulas + normalization are deterministic + readable.
- **News integration.** Tempting for the "why did X happen?" question but
  introduces an ungrounded source. v2 stays inside what the wire data +
  derived analytics can prove.
- **Cross-day per-event prose changes.** v1 narrative-layer rows stay
  immutable once written; v2 changes the synthesis + weekly tiers, not
  the per-event ones.
- **Real regime detection at the daily layer.** Day-1 of an anomaly is
  still not a regime change. Real regime detection lives at the weekly
  aggregator, where multi-day persistence is observable.

---

## 8. Why this design and not the alternatives

A few directions considered and rejected for v2:

### Why not "just use a better model"

A frontier model would write more varied prose without any of this
infrastructure. But the prose would still be describing the same
LW-dominant event lists. A larger model improves prose quality, not
analytical content. The bottleneck is the *input*, not the *renderer*.

(That said: a larger model is independently worth piloting for v2.5 once
the Phase 1–3 changes land.)

### Why not "let the model find its own analytical thesis"

Tempting — give the model the full breakdown and let it identify what's
interesting. Rejected because (a) the model has no baseline distribution
to compare against, so it can't know what's anomalous, and (b) without
structured grounding for the analytical claim, the verifier can't check
it. Pre-computing the anomaly signals code-side and letting the model
narrate them keeps both properties.

### Why not "remove the synthesis layer entirely and just show the data_table"

Defensible. The structured tier (executive summary, headline events, top
per-scorer, notable extremes) already carries the day's quantitative
content. The prose layer is journalism — narrative-flow integration of
the same content. Some readers prefer scannable; some prefer prose.
Removing prose loses the latter. The right answer is: keep both, raise
the prose's information content to match the structured tier's.

### Why not "do all this for the per-event prose too"

The per-event prose already does grounded description well — every figure
traces, the canonical vocabulary holds, the verifier rate is 99.8%. The
problem isn't at the per-event tier; it's at the aggregation tiers
(synthesis + weekly aggregate) where the system has the opportunity to
say something *across* events and currently doesn't. v2 targets the
aggregation tiers specifically.

---

## 9. Open questions

These need answers before Phase 1 work starts:

1. **Score normalization baseline window.** 30-day vs 60-day vs full-
   history. Trade-off: longer windows are more stable but slower to adapt
   to genuine market-structure changes (which we'd want to detect at the
   weekly aggregator, not absorb at the daily scoring layer).

2. **Whether the data_table's `day_anomalies` block goes into the public
   API.** Analysts want it. Casual readers don't. Probably yes (in a
   "today's signal" sidebar), but the surface design needs work.

3. **How much exemplar event selection to defer to code vs LLM.** Phase 3
   sketch has code selecting 5–10 exemplar events per analytical signal.
   Alternative: code provides the full event list + the signal, model
   picks. Probably code-selected for grounding strength, but worth
   piloting both.

4. **Whether to ship v2 in pieces or as a single overnight cutover.**
   Phase 1 alone changes selection materially — the dataset structure
   changes. Probably staged: Phase 1 + 2 land, observe, then Phase 3
   builds on the improved selection. Phase 4–6 are independent enough to
   ship one at a time.

5. **Backward compatibility on the narrative-layer schema.** Phase 2 adds
   columns to `daily_synthesis.data_table`; Phase 3 changes synthesis
   prompt and content shape. Old prose stays in the table with old
   prompt_version; new prose appears with new prompt_version. The API
   already handles this pattern (filters by latest prompt_version per
   trading_date).

---

## 10. Summary

v1 ships a grounded *description* pipeline. The compute layer for
analysis is built; the analytical reasoning layer is not. The synthesis
prose restates the day's highest-scored events instead of identifying
what makes today distinctive. The root cause is structural — score-
formula magnitude differences feed the model a biased event diet — and
the fix has six phases starting with score-formula rebalancing.

The verifier moat, the structured tier, the content-addressed caching,
and the per-event prose pipeline all stay. v2 extends the aggregation
tiers (synthesis + weekly aggregate) to derive insights, not restate
events.

The single sharpest evaluation: a reader given two days' synthesis prose
with dates removed should be able to tell which day was which. v1 fails
this test for most day pairs. v2 succeeds when the prose carries
analytical content that distinguishes the days.
