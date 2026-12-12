# Fitness age (Body age)

A rolling 30-day number you can read at a glance, and the **pace of aging** that follows from it.

## What it is

Fitness age is a **wellness comparison**, not a biological or clinical age. It answers one question: *"How do my habits and fitness of the last 30 days compare with the typical person of my age, expressed in years?"*
Below your real age, you are doing better than typical; above it, worse. It says nothing about how old your body, cells or organs are, and it carries no medical meaning.

It is worked out **on the phone**, from data the app already holds. Nothing is sent anywhere.

## How it is made

The nine inputs now use a rolling 30-calendar-day window. Existing break-even values are retained; activity totals are converted to weekly-equivalent minutes before applying the existing weekly break-even points. The change is only the mapping from each metric reading to years added to or removed from calendar age.

Each factor is mapped piecewise-linearly around its existing break-even, which remains exactly **zero years**. The nine year contributions are summed, then the combined adjustment is clamped to −25 through +25 years:

```
Raw adjustment = sum(years from the available nine inputs)
Adjustment = clamp(raw adjustment, −25, +25)
Body age = calendar age + adjustment
```

The displayed contribution for each factor is the same value used in the raw sum; when the combined adjustment reaches the ±25-year cap, the displayed age uses the capped total. The nine factor mappings use the endpoints in the table below. Strength now reaches +1.5 years at zero weekly strength activity, and low lean body mass reaches +5.5 years at or below 60%. The result is allowed below 18 internally; every WHOOP Age display shows **<18** instead of the exact value.

### The nine inputs

The existing break-even points have not changed. Daily readings are averaged across the rolling 30-day window; weekly activity break-evens below use 30-day totals converted to a seven-day equivalent. The endpoints below describe the new year mapping.

| Input | Existing break-even (still neutral) | Requested year mapping |
|---|---:|---|
| **Resting heart rate** | 60 bpm | 40 bpm = −4 years; 80 bpm = +1.5 years |
| **VO₂ max** | Existing age-and-sex expected VO₂ max | 15 = +9 years; 70 or higher = −9 years |
| **Sleep duration** | 7.5 h | 4 h = +2.5 years; 9 h = −1.5 years |
| **Sleep consistency** | 70% | 40% = +1 year; 100% = −1.5 years |
| **Steps** | 7,000/day | 0 = +2.5 years; 16,000/day = −2.5 years |
| **Heart-rate zones 1–3** | 92 min/week | 0 = +1 year; 180 min (3 h)/week = −2 years |
| **Heart-rate zones 4–5** | 10 min/week | 0 = +0.5 years; 60 min (1 h)/week = −2 years |
| **Strength activity** | 45 min/week | 0 = +1.5 years; 240 min (4 h)/week = −2 years |
| **Lean body mass** | 78% | 60% or lower = +5.5 years; 90% = −0.5 years |

The break-even points are deliberately not moved to the midpoints of the endpoints. For example, the resting-heart-rate break-even remains 60 bpm, and the VO₂ max break-even remains the existing age-and-sex reference. This means the interpolation on either side of a break-even can have different slopes.

Heart-rate variability is not one of the nine displayed inputs. If another caller supplies it, its previous contribution conversion is retained; the WHOOP Age page and weekly inputs do not include it.

### What is left out, and never guessed

An input with no data (no steps for three days, no VO₂ max you typed or can be worked out without a waist, no body fat reading) is **listed as "No data" with what it needs** and does not count as zero. A Body age needs at least **3 inputs**.
The engine retains its existing minimum of **3 available inputs** before showing an age. The iOS page shows whole years and displays `<18` for calculated values below 18.

## The 30-day window and weekly history

- **The latest 30 calendar days** make the number the WHOOP Age page and the Health tab show; both read it through one function, so they cannot differ.
- **Refreshed and stored weekly, on Saturday.** Each Saturday's history point is calculated from the 30 days ending on that Saturday (`body_age` in `metricSeries`, with `vitality` beside it for the computed source). The trend pages and the pace read those weekly values.
- The rolling window is read by one reader (`VitalityWeekReader`) for the stored number, the page's breakdown and the Health tab, so the number stored, the factors listed and the figure drawn are made from the same rolling window the same way.

## Pace of aging

The Body age moves by one year per calendar year plus the change in its offset, so the pace is `1 + slope of the offset`: **1.0×** is aging at the speed of the calendar, **below 1** slower, **below 0** younger over time. A weekly snapshot of the rolling 30-day value is noisy, so a line is fitted through up to 26 weekly readings, the noise around it is measured
and the slope is pulled towards 1.0× in proportion to it. The dial runs from −1.0× to 3.0× and needs six weekly readings spanning five weeks. See [CALCULATIONS.md](CALCULATIONS.md#pace-of-aging). Code: `PaceOfAging`.

## When the model changes

The weeks stored by an older version are on another scale (the first version of this model had six inputs and other break-even points), and a pace fitted across them and new weeks would read the step between them as a change in you. So the stored history carries a mark, `body_age_model`, and the first time a version with a newer model opens:

1. the last **26 completed weeks** are worked out again with the current model, from the 30 calendar days ending at each snapshot date and the series the app holds for them;
2. the older `body_age` and `vitality` rows of the computed source are dropped;
3. the mark is written last, so a pass that was cut short runs again.

A 30-day window with too little recorded is left out and never filled in, so the history may start later than the old one did, and a 30-day window whose heart-rate samples are gone has fewer inputs than a recent one. A restore that replaces the database brings back a database without the mark, which is rebuilt the same way. Code: `BodyAgeHistory` (the pure part) and `IntelligenceEngine.rebuildBodyAgeHistoryIfNeeded`.

## What was before

NOOP's Fitness Age estimated VO₂ max from the Nes 2011 non-exercise model (HUNT3) with resting heart rate and a reconstructed activity index, and read the age at which a reference person would have that VO₂ max. That model (`FitnessAgeEngine`) is still in the repository and the macOS app still uses it; the iOS app no longer shows it, and the Vitality score, which was the Body age on a 0 to 100 scale, is no longer shown either.

## Honesty

- This is a **wellness comparison expressed in years**, not a biological age, a clinical assessment or a diagnosis. It says nothing about disease or longevity.
- The per-input curves are a conservative reading of the cited work, not a re-fit. The sources measure self-reported activity or other populations, while these inputs are minutes in heart-rate zones and a wrist's resting heart rate, so the match is approximate. The zone, strength and lean-mass inputs are the least certain.
- Treat it as a **direction of travel over weeks**, not a precise readout.

## References

Named by author, journal, year and topic, as the code comments cite them:

- Kaminsky LA et al., *Mayo Clin Proc* 2015: reference VO₂ max values by age and sex (FRIEND registry).
- Wen CP et al., *Lancet* 2011: the minimum amount of moderate activity that lowers all-cause mortality.
- Momma H et al., *Br J Sports Med* 2022: muscle-strengthening activity and mortality.
- Arem H et al., *JAMA Intern Med* 2015, and Stamatakis E et al., *Nat Med* 2022: vigorous activity and mortality.
- UK Biobank cohorts on resting heart rate and on sleep regularity, and pooled step-count and mortality meta-analyses.
- Nes BM et al., *Med Sci Sports Exerc* 2011 (HUNT3): the non-exercise VO₂ max model NOOP's Fitness Age uses.
