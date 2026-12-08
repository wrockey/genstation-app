# Changelog

## 2.1.1 (build 22) — catalog maintenance, unreleased (November–December 2026)

Source-only maintenance of the archived 2.1 code; not an App Store release. Details and evidence:
`docs/maintenance/2026-11-05-model-catalog-update.md`.

- Added AI/ML API models: GPT Image 2.6 Flare and Sunburst, Nano Banana 2.1, Kling 4.0 text-to-video
  and image-to-video (new parameter table: 720p/1080p, 3–30 s).
- xAI retired `grok-imagine-image-quality` on November 2, 2026 (it now redirects to Grok Imagine
  Image 2.0 at low quality). It is no longer offered in the Grok picker; saved selections switch to
  Grok Imagine Image 2.0. History items still resolve.
- Fixed: a Kling 4.0 request with a last frame would have been refused by the Kling 3.0 audio rule.
- Re-checked the request schemas of every supported AI/ML API model against the live documentation;
  no table needed correcting.
- Prompt enhancer models updated (most had been shut down): Gemini 3.5 Flash-Lite, Gemini 3.8 Flash,
  GPT-5.4 Mini, Claude Haiku 5.5 and Grok 4.3, with reasoning off or minimal. A saved choice moves to
  its successor. Details: `docs/maintenance/2026-11-05-prompt-enhancer-models.md`.
- Fixed shut-down models in Describe Image (now Gemini 3.5 Flash-Lite) and in the first-launch sample
  image (Gemini: Nano Banana 2; AI/ML API: GPT Image 2 at low quality instead of DALL-E 3).
- Fixed: after an app update, the AI/ML API model list saved by the previous build (kept up to 24
  hours) hid models added in the update until it expired or Refresh was pressed. A list saved by a
  different version or build is now refetched at launch.
- Fixed: after a video submission was confirmed, the prompt was cleared and "Enter a prompt" appeared
  under the Submit button. The prompt now stays in the form and "Prompt submitted" is shown briefly.
- Fixed: when the output folder was moved, deleted, or copied back to its old path (where the old
  permission no longer applies), history showed no media and nothing said why. At launch GenStation
  now says the folder can't be found or opened and offers to choose it; when macOS followed a moved
  folder, it offers to update history. Choosing a folder from any picker points history items whose
  files are missing at the same files in the chosen folder. History entries are never removed.
- Fixed: an original that could not be saved to the output folder was written to Downloads or the
  app's temporary folder without saying so, and the sandboxed Downloads fallback itself failed
  ("The file "Downloads" couldn't be opened."). History items now record where such an original
  landed; History and Jobs show it and offer Move to Output Folder, or Re-download when the file is
  gone. Re-downloading only reads the existing provider job or stored link; nothing is generated
  again. `recover_video_job` does the same for finished agent videos.
- Video first and last frames keep their AI-provenance labels: originals are uploaded unchanged when
  the model accepts them, and a re-encode keeps the AI label while removing location, serial numbers
  and owner names. New setting "Mark uploaded images as AI-generated when known" (on by default).
  The approval prompt, History and agent job results show per-frame provenance.
- Agents: `generate_video` and `validate_video_request` accept `input_image_method`
  (`app_setting`, `imgbb` or `base64`) to choose for one request whether frames go to ImgBB as
  public links or inline, without changing the app setting. It needs an ImgBB key saved in the app;
  the approval prompt shows the choice and validation reports the resolved `input_hosting`. The
  "already active" video error now names the active job.
- Tools: `tools/aiml_catalog_check.py` (new-model and schema-drift report) and
  `tools/linux-swift-test.sh` (run the package tests on Linux).

## 2.1 — final source, never released (October 2026)

This is the last version of GenStation. It was prepared for the App Store but not submitted; the app
was withdrawn and the source published under the MIT License instead.

**Providers and models**
- Repaired image and video generation for Google Gemini, xAI Grok and AI/ML API after provider changes.
- Curated model catalog with per-model request schemas captured from the providers, replacing the
  older hand-written model registry. Unsupported or retired models are locked out instead of failing.
- Model favorites and search; GPT Image 2/2.5 edits with up to 16 reference images.
- Simpler single-provider setup with connection checks that do not generate anything.

**Library and jobs**
- Revise and Animate actions on history items prepare new image or video drafts.
- Jobs panel for in-flight work, recovery of already-generated results after a failed download or
  restart, and provider-reported costs where available.
- Mac: Copy Image, fixes to full-screen export and to stale history thumbnails.
- Mac: paint-to-edit mask inpainting for GPT Image models.

**ComfyUI**
- Durable named saved workflows, named workflow inputs, and recovery of existing outputs without
  resubmitting.

**Agents (macOS, experimental)**
- Local MCP server running inside the app's own sandbox, with signed-peer authentication.
- Image generation and editing with individual approval in the app, durable request IDs, job
  discovery and waiting, scoped access to originals, history folders and palette styles.
- AI/ML API video and saved ComfyUI workflows through MCP, each individually approved.
- Optional spending-threshold approval for AI/ML API and xAI images (off by default, not tested live).

## 2.0 — February 23, 2026

First 2.x App Store release.

## 1.0.1 — December 2025

App Store bug-fix release for iOS and macOS.

## 1.0 — December 2025

First App Store release for iOS and macOS.
