# Model catalog update — 2026-11-05

A maintenance pass on the archived 2.1 source: which mainstream image/video models appeared on
AI/ML API since the September 2026 intake, whether the request schemas of the models GenStation
already admits are still valid, and whether the native xAI (Grok) image/video integration matches
xAI's current documentation.

**No generation requests were made and no credits were spent.** Every source below is a public,
unauthenticated documentation or metadata endpoint.

## Sources (all fetched 2026-11-05)

| Source | Used for |
|---|---|
| `GET https://api.aimlapi.com/models` (951 entries) | Release dates, display names, aliases, endpoint types |
| `GET https://api.aimlapi.com/docs-json?model=…&endpoint=…` | Per-model request schemas (OpenAPI 3.0) |
| `https://docs.x.ai/developers/models.md` | Current xAI model list and pricing |
| `https://docs.x.ai/developers/rest-api-reference/inference/images.md`, `…/videos.md` | xAI request bodies |
| `https://docs.x.ai/developers/model-capabilities/images/generation.md`, `…/images/editing.md`, `…/video/generation.md` | `quality`, resolution, aspect ratio, audio |
| `https://docs.x.ai/developers/migration/imagine-image-quality-nov-2.md` | Retirement of `grok-imagine-image-quality` |

The captured `/models` entries and schemas for the new models are committed as
`Packages/GenStationCore/Tests/GenStationCoreTests/Fixtures/2026-11-{image,video}-intake-{models,schemas}.json`.
Reproduce the survey with `python3 -I tools/aiml_catalog_check.py --since 2026-08-01`.

## 1. Existing AI/ML API models — schema drift

All 19 admitted models are still served. Compared with the captured fixtures:

| Model | Change in the published schema | Effect on GenStation |
|---|---|---|
| Wan 3.0, MiniMax H3 Max, Seedance 2.0, Veo 3.1 (×4), Kling 3.0 (×2), Seedream 5.0 Pro/Lite, Nano Banana 2, GPT Image 2.5 (generation) | none | — |
| GPT Image 2 (generation) | `size` gains `auto` | Additive; current values still valid |
| GPT Image 2.5 Flare/Sunburst (edits) | `output_compression` becomes nullable | None |
| Nano Banana Pro (`gemini-3-pro-image-preview`) | `num_images` gains `minimum: 1` | None (app sends ≥ 1) |
| Nano Banana Pro Edit, FLUX.2 Max | schema becomes `anyOf` of two branches; branch 0 equals the old schema, branch 1 is an alternative (fal.ai-style) shape | None — payloads still match branch 0 |
| Seedance 2.5 | `aspect_ratio` gains `adaptive`; `duration` gains `-1`; new `task_type` (edit/extend) | Additive; edit/extend are video-editing features this release deliberately excludes |

**Conclusion: no parameter table needed correcting.** No change removes or narrows a value
GenStation sends.

## 2. New AI/ML API models — what was added and why

| Released | Model | Decision | Rationale |
|---|---|---|---|
| 2026-11-05 | **GPT Image 2.6 Flare / Sunburst** (`openai/gpt-image-2.6-*`) | **Added** | OpenAI flagship. Schema is a strict superset of 2.5 (every value the 2.5 table emits is valid), so it reuses the 2.5 table and capability fields. |
| 2026-10-06 | **Nano Banana 2.1** (`google/gemini-nano-banana-2.1`) | **Added** | Google flagship update. Request schema byte-identical to Nano Banana 2, so it reuses that table, in the same family. |
| 2026-10-15 | **Kling 4.0** text-to-video and image-to-video (`kling-video/v4/*`) | **Added** (new table) | Major Kling release. Differs from 3.0: no `negative_prompt`/`cfg_scale`/`generate_audio`/`shot_type`; adds `resolution` (720p/1080p); 3–30 s; prompt ≤ 2,500 characters. |
| 2026-10-15 | Kling 4.0 reference-to-video, video-to-video edit | Not added | Reference and video-editing workflows are outside this release's bounded text/first-frame/last-frame scope (`ReleaseModelPolicy`). |
| 2026-08-27, 2026-11-05 | Gemini Omni 1.1 / 1.2 Flash | Not added | A conversational video generation **and editing** model (`task`, `video_url`, `previous_interaction_id`, prompt-tag image roles). Its value is the editing/conversation workflow the release excludes; a text/image-only subset would misrepresent it. Candidate for a future feature. |
| 2026-08-12 | FLUX.3 Video (t2v/i2v/v2v, draft and full) | Not added | Mainstream-adjacent; a clean candidate for a later intake (5–20 s, hd/fhd, audio, `safety_tolerance`, up to 10 mid keyframes). Deferred to keep this change focused. |
| 2026-08-13 | Kling 3.0 Omni (720p/1080p) | Not added | Superseded by Kling 4.0 within two months. |
| 2026-10-14 | `x-ai/grok-imagine-image-2.0` via AI/ML API | Not added | GenStation calls xAI natively for this model. |
| 2026-09-26 – 10-01 | `typesafe/jev-router`, `liquid/d1-router`, `aimlapi/dynamic-router` | Not added | Routers, not models. |

GPT Image 2.5 and Nano Banana 2 remain `.current` alongside their successors: both are still served
at different prices, and the 2.6 models had no field record on the day they were released.

### Defaults chosen for Kling 4.0

`resolution` defaults to **720p** (the API's default is 1080p) and `duration` to **5 s**, matching the
September tables' cost-conscious defaults. `multi_prompt` is not modeled: 4.0 changed it from an array
of strings to per-shot objects, and the app's newline-to-shot splitting stays limited to 3.0.

### Behavior fixes made along the way

- `VideoRequestPolicy`: the Kling 3.0 rule "no audio with a last frame" fired for any Kling id whose
  stored `generate_audio` was not `false` — including Kling 4.0, which has no audio parameter, so a
  last frame would always have been refused. It now applies only when the model's table has a
  `generate_audio` row. Kling 4.0's 2,500-character prompt limit is enforced before submission.
- `VideoWorkflowGuide`: Kling 4.0 has its own guide (previously any Kling id got the 3.0 text).

## 3. xAI (Grok) native integration

| Area | Docs say | GenStation | Action |
|---|---|---|---|
| `grok-imagine-image-quality` | **Retired 2026-11-02**; requests redirect to `grok-imagine-image-2.0` at `quality: "low"` and are billed at that rate | Offered as a current "Quality (2K)" option | **Fixed**: row is `.superseded` (still resolves for history), Grok picker shows only `.current` rows, a saved selection heals to 2.0 at launch, onboarding text updated |
| Image endpoints | `POST /v1/images/generations`, `POST /v1/images/edits` (JSON; `image: {url, type}`) | Same | Valid |
| Image `resolution` | `1k`, `2k` (REST reference also lists `1.5k`) | `1k`, `2k` | Valid |
| Image `aspect_ratio` | 1:1 … 2:1/1:2, 19.5:9, 20:9, 21:9, 5:2, auto; 21:9 and 5:2 only on 2.0 | 14 ratios, without 21:9 and 5:2 | Valid (subset). Adding the two needs a per-model picker — follow-up |
| Image `quality` (2.0 only) | `low`/`medium`/`auto`; default `auto` = low for generation, medium for edits | Not sent (so `auto`) | Valid. Exposing it is a follow-up |
| Multi-image edits | 2.0 accepts up to 5 sources via `images` | Sends one `image` | Valid. Follow-up |
| Video `grok-imagine-video-1.5` | duration 1–15 (default 8), 480p/720p/1080p, ratios incl. 21:9 and 5:2, `generate_audio` (guide) | duration 1–15, same resolutions, 7 ratios, `generate_audio` | Valid |
| `grok-imagine-video-1.5-lite` | Cheapest video model ($0.02/s) | Not offered | Follow-up candidate |

## 4. How this was verified

There is no Mac in the cloud session, so the package tests were run on Linux with
`tools/linux-swift-test.sh` (Swift 6.0.3, Ubuntu 24.04), which applies Linux-only shims to a temporary
copy and never to the repository. The script header lists every difference from a macOS run.

| Run | Result |
|---|---|
| Unmodified code (baseline) | 435 tests: 433 passed, 2 failed — both Linux URL-parsing differences in ComfyUI tests |
| After this change | 438 tests: 436 passed, the same 2 failed |

New tests: `ReleaseRepairTests.testNovemberIntakeMatchesPublishedSchemasAndNames` (every probe of the
GPT Image 2.6 and Nano Banana 2.1 tables emits only documented keys and enum values; display names equal
the vendor's), `VideoReleaseTests.testKling4FrameAndPromptConstraints`, and
`CatalogGrokTests.testRetiredQualitySlugIsResolvableButNotOffered`.
`VideoReleaseTests.testEverySupportedAIMLVideoChoiceMatchesOneCompleteCurrentSchemaBranch` now reads
both video intake fixtures, so every Kling 4.0 picker value × 0/1/2 frames is checked against the
published schema.

Kling 4.0 is exempt from the legacy golden-payload and alias-equivalence checks
(`AliasGroups.schemaVerifiedVideoIDs`), exactly like the September video intake: those goldens record
the deleted legacy builders and must never be generated from the current encoder. GPT Image 2.6 and
Nano Banana 2.1 reuse existing tables, so their golden map entries point at existing recordings, as
GPT Image 2.5's did.

**Not verified here:** the macOS/iOS app target was not built (no Xcode). The app-side edits are three
small expressions in `ConfigurationSection.swift`, `GenStationApp.swift` and `HelperViews.swift`. Before
relying on the new models, run on a Mac:

```bash
cd Packages/GenStationCore && swift test
```

```bash
xcodebuild -scheme GenStation -configuration Debug -destination 'platform=macOS'
```

and make one low-cost live generation per new model (each one costs money).

## Mac verification — 2026-11-05 (later the same day)

On macOS with Xcode, after the 2.1.1 (build 20) follow-up: `swift test` in `Packages/GenStationCore`
ran 452 tests with 1 opt-in skip and 0 failures; the macOS Release and iOS Simulator builds succeeded.
After a model-list refresh, GPT Image 2.6 Flare and Sunburst appeared in the macOS model picker. No
generation, enhancement or Describe Image request has been made with the new models yet.
