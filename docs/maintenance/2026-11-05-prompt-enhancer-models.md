# Prompt enhancer and auxiliary text/image models — 2026-11-05

Follow-up to `2026-11-05-model-catalog-update.md`. The prompt enhancer
(`GenStation/Create/PromptEnhancer.swift`) and two auxiliary calls had model ids hard-coded outside the
catalog, and most of them had been shut down. **No requests were made to any model**; everything below
comes from public documentation and unauthenticated metadata endpoints, fetched 2026-11-05.

## Sources

| Source | Used for |
|---|---|
| `GET https://api.aimlapi.com/models` and per-model `docs-json` | Which chat models AI/ML API serves; their request schemas |
| `https://ai.google.dev/gemini-api/docs/models.md.txt`, `…/deprecations.md.txt`, `…/thinking.md.txt`, `https://aistudio.google.com/llms-full.txt` | Gemini model status, shutdown dates, `thinkingLevel` rules |
| `https://docs.x.ai/developers/models.md`, `…/models/grok-4.3.md`, `…/migration/may-15-retirement.md`, `…/model-capabilities/text/reasoning.md` | xAI text models and reasoning controls |

## Prompt enhancer

| Slot | Before | Status of the old model | After | Request settings |
|---|---|---|---|---|
| Gemini, Fast | `gemini-2.0-flash` | Shut down 2026-06-01 (Google); not on AI/ML API | `gemini-3.5-flash-lite` | Native: `thinkingLevel: "minimal"`. AI/ML: default (minimal) |
| Gemini, Balanced | `gemini-2.5-flash` | Deprecated; redirected to 3.5 Flash-Lite from 2026-12-01 | `gemini-3.8-flash` | Native: `thinkingLevel: "low"` ("minimal" unsupported). AI/ML: `reasoning_effort: "low"` |
| GPT | `gpt-4o-mini` | Still served, 2024 generation | `gpt-5.4-mini` (AI/ML `openai/gpt-5.4-mini`) | `reasoning_effort: "none"` |
| Claude | `claude-3-5-haiku-20241022` | Not served by AI/ML API | `claude-haiku-5-5` (AI/ML `anthropic/claude-haiku-5.5`) | Default (no thinking unless requested) |
| Grok | `grok-3-mini` / `x-ai/grok-3-mini` | Absent from xAI docs; the AI/ML spelling is not served | `grok-4.3` (AI/ML `x-ai/grok-4-3`) | xAI: `reasoning_effort: "none"`. AI/ML: default `low` (its schema has no "none") |

Why these: each is the provider's current fast/low-cost tier. Gemini 3.5 Flash-Lite is also Google's own
redirect target for 2.5 Flash. Gemini 4 Argon (a flagship reasoning model, released 2026-10-13) was
considered and rejected for this job: rewriting one prompt gains little from deep reasoning, and costs
more in latency and money.

Request changes, now defined once on `EnhancementModel` (`geminiGenerationConfig`, `chatRequestBody`)
instead of six times:

- **No `temperature`.** Previously 0.7 (single) / 0.9 (batch). Google recommends removing it for all
  Gemini 3.x models; Claude Haiku 5.5's schema has no such field; reasoning-capable GPT models only
  guarantee the default. Output may be slightly less varied than before.
- **`thinkingBudget: 0` removed** in favour of `thinkingLevel`. The old code keyed it on "2.5" in the
  model id, so it would never have applied to 3.x, and sending both fields is a 400.
- **Output limits raised** from 500/1024 (single) and 4000 (batch) to 2048 and 8192. Reasoning tokens
  count toward the limit on Gemini and on the AI/ML-routed Grok; a low limit could truncate the
  answer. Only generated tokens are billed.
- **Saved selections migrate**: `EnhancementModel(storedValue:)` maps each old id to its successor, so a
  user's last-used model is kept rather than reset.

## Other hard-coded models fixed

| Place | Before | After | Why |
|---|---|---|---|
| Describe image (`Shell/ContentView+Generation.swift`) | `gemini-2.0-flash` | `gemini-3.5-flash-lite` | Shut down; Flash-Lite is stable and accepts image input |
| Onboarding sample image, Gemini (`Shared/HelperViews.swift`) | `gemini-2.0-flash-exp-image-generation` | `gemini-3.1-flash-image` (Nano Banana 2, stable) | Gemini 2.0 image previews shut down |
| Onboarding sample image, AI/ML API (`Shared/HelperViews.swift`) | `dall-e-3` | `openai/gpt-image-2`, `quality: "low"` | `dall-e-3` no longer served; same request shape; admitted by `ReleaseModelPolicy` |

## Verification

- The new `EnhancementModel` code was extracted and compiled on Linux (Swift 6.0.3) with a check program:
  every old stored id maps to its successor, every current id round-trips, no request carries
  `temperature` or `thinkingBudget`, and each AI/ML request body uses only keys and enum values present in
  that model's published schema.
- `tools/linux-swift-test.sh`: 438 tests, 436 pass; the same 2 Linux-only failures as before.
- **Not verified:** the app target was not built (SwiftUI, no Xcode here), and no live request was made.
  On a Mac, build the app, then try Enhance once per model and the Describe Image action.

## Mac verification — 2026-11-05 (later the same day)

On macOS with Xcode, after the 2.1.1 (build 20) follow-up: `swift test` in `Packages/GenStationCore`
ran 452 tests with 1 opt-in skip and 0 failures; the macOS Release and iOS Simulator builds succeeded.
After a model-list refresh, GPT Image 2.6 Flare and Sunburst appeared in the macOS model picker. No
generation, enhancement or Describe Image request has been made with the new models yet.
