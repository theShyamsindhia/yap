# Live Search question replay

Local development evaluation, 16 December 2026. All prompts, recordings and search results in this exercise were synthetic. No searches were sent. The baseline uses the question, partial and ranking functions from v0.1.75 against the same test data. The current implementation also ran in the Swift test target.

## What was measured

Each question has a supporting passage and a plausible distraction. The test runs both source orders and then tries the distraction alone. In a useful trial, the last prompt leads to the supporting passage at rank one. Speech trials also require the expected subject terms. A separate brevity check requires at most 32 normalized words with an expected answer token in the first 22. These are proxies. A result can contain the token while misstating the answer. Two orders of one question are correlated.

The ranking test gives each detected prompt the same candidate passages, including prompts that would only have local or click access. It isolates source selection from provider availability. It does not measure internet coverage, live delivery, user satisfaction or the probability of a correct AI answer.

## Development

| Round | Useful / 48 | Wrong top passage | Spurious automatic candidates / 40 controls |
|---|---:|---:|---:|
| v0.1.75 | 16 | 20 | 2 |
| 1 | 18 | 22 | 0 |
| 2 | 37 | 7 | 0 |
| 3 | 47 | 1 | 0 |
| 4 | 48 | 0 | 0 |
| 5 | 48 | 0 | 0 |
| 6 | 48 | 0 | 0 |
| 7 | 48 | 0 | 0 |

Initially a stricter question detector reduced noise but still picked plausible distractions. Ranking individual sentences by subject and the kind of evidence requested made the biggest difference. The harder set of 12 pairs checked article titles, incidental years and unrelated quantities. Rounds 5, 6 and 7 scored 22, 24 and 24 out of 24. Across both sets, the last two rounds accepted zero of 36 distractor-only inputs. Two current-information controls remained click-only.

The local Gemma 4 E2B test used the misleading result first on 24 development questions. It returned 23 accepted summaries and one source excerpt. All met the short-answer token check. Other fixtures check empty results, disagreement about explicit counts, uncertainty and cancellation. The count check cannot resolve arbitrary contradictions or verify a source.

## Speech and the reserved test

Samantha and Rishi spoke the same 24 questions and 40 controls at 165 and 185 words per minute. Parakeet received 16 kHz audio in 4096-sample blocks. With the revised text logic, synthetic leading silence of 0, 160, 256, 320, 512 and 640 ms yielded 16, 28, 31, 29, 29 and 28 useful questions out of 48 respectively in both orders. The decoder now gets one zero-filled block in question mode. No earlier microphone audio is read. An extra 200 ms before automatic requests gave a correction more time to arrive. Longer topic streams retain the original decoder framing after a separate binary-search fixture regressed with priming.

Daniel spoke 12 separately reserved questions and 20 controls at 170 words per minute. Several concepts also appear in the challenge set. The scripts and voice were reserved, the topics were not all new.

| Input | v0.1.75 | First evaluation | After inspecting misses |
|---|---:|---:|---:|
| Text, useful / 24 | 7 | 21 | 22 |
| Synthetic speech, useful / 24 | 5 | 13 | 14 |
| Text controls eligible for automatic search / 20 | 1 | 0 | 0 |
| Spoken controls eligible for automatic search / 20 | 1 | 1 | 0 |

A two-word cancellation survived without punctuation. A passage about large animals in an ocean outranked one identifying the largest ocean. Both became regression tests. The last column reuses those cases. A past-tense mismatch still led to abstention in both orders. Speech substitutions were the biggest remaining issue. Of nine reserved questions with a modeled automatic candidate, four missed at least one expected term. That includes inflection and spelling mismatches. Passing the result test does not guarantee a safe or useful automatic query.

The ordinary replay allows 1.1 seconds of trailing silence, no Voice ID or VAD, and a fresh search for each clip. The timing stress test drops one trailing block and only publishes complete groups of five, approximating the cadence used for owner checks. It assumes every complete group passes. It neither evaluates voice verification nor tests actual capture. No identity requirement was weakened. Network timing, cancellation after dispatch, chip throttling, real meeting caption delays and multiple speakers remain unmeasured.

Across all three voices, the tuned replay produced a useful passage in both orders for 38 of 60 spoken questions. The 60 include 24 scripts repeated on two voices. Shortening the tail by one block left the individual-block score at 38. Publishing only every five blocks reduced it to 27 with the full tail and 17 with the shorter tail. This isolates a sensitivity to output timing. It is not a measurement of a particular speaker or their enrollment.

Zero of 100 spoken controls qualified for automatic web on the final replay. Of 41 positive clips with some eligible automatic prompt, 13 missed an expected subject term. That is a reason to keep automatic search opt-in even when distractor rejection looks good. A provider could return a convincing answer to a misheard question. The fixed passages do not simulate that failure.

## Reproduce the current checks

From the native directory on a Mac with SwiftPM dependencies available, run the focused tests. The optional speech replay needs the cached Parakeet model, macOS voices and ffmpeg. The optional summary pass needs the installed helper and cached local model. The real provider test stays disabled.

```sh
cd native
swift test --jobs 4 --filter 'LiveQuestion|AmbientLiveSearch|AmbientWebAnswer'
YAP_QUESTION_VOICES=Samantha,Rishi,Daniel \
YAP_QUESTION_SUMMARIES=1 \
YAP_MLX_PATH=/Applications/Yap.app/Contents/MacOS/yap-mlx \
swift test --jobs 4 --filter LiveQuestionSimulationTests
```

The audio test creates temporary files and removes them on completion. Voice and model versions can change the results. Earlier development rounds are historical observations. The tests exercise the current rules.
