# Screenshot auto-crop groundwork

`suggestAutoCrop` validates an injected inference result and returns an editable
rectangle or an abstention. It takes EXIF-oriented image bytes with the source
framing intact. The rectangle uses `{x, y, width, height}` normalized to
`[0, 1]` from the top left, with positive size and both far edges at most 1.
The editor owns conversion to rendered pixels. In an integration, request a
suggestion only when the user asks for one. Preview it against the same oriented
source and pass it to the editor as a draft that the user can adjust or discard.
Apply through the editor's normal explicit save action. Bind the result to the
source rendition and edit state used for the request, and discard stale results
when the source, draft, or selected meme changes.

The experimental layout baseline looks for full-width top and bottom bars with
aligned color changes at both edges. Layout + OCR runs the same baseline and
uses confident text quadrilaterals to veto a crop whose boundary crosses text.
Coordinates never widen the proposed crop. Text wholly inside a removable band
can be chrome or part of the meme. The baseline has no way to classify that
case. Its fixed score is a heuristic, with a separate experimental text
confidence cutoff. An injected OCR function returns geometry and confidence
only. Malformed or out-of-range coordinate data produces an abstention. Inference failures and
cancellation propagate to the caller.

## Evaluate quality

Run `pnpm exec vitest run lib/media/auto-crop`. The synthetic PNGs are generated
locally from source artwork in this directory. Each labeled crop records
intersection over union (IoU), fraction of each protected region retained, and
fraction of each chrome region remaining. The comparisons below use real layout
analysis on the raster, with injected OCR geometry. All scores are for these
seven synthetic cases.

| Case | Layout only | Layout + injected OCR |
| --- | --- | --- |
| Light feed with headline, embedded caption and watermark | IoU 1.00, all protected regions 100%, chrome 0% | Same |
| Dark feed with two panels | IoU 1.00, both panels 100%, chrome 0% | Same |
| Chat | IoU 1.00, both bubbles 100%, private header and composer 0% | Same |
| Already cropped | Abstains | Abstains |
| Ambiguous border | Abstains | Abstains |
| Caption crossing apparent footer | Unsafe suggestion, 50% of caption region retained | Abstains |
| Holdout caption wholly inside apparent footer | Unsafe suggestion, 0% of caption region retained | Same |

The layout baseline abstained on 2 of 4 cases labeled for abstention. The OCR
veto raised that to 3 of 4. Both modes suggested a crop for all 3 cases labeled
for cropping. Layout reports no clear crop for the already-cropped and
ambiguous-border cases. The held-out detached-caption case was added after
choosing the rule and thresholds and the rule was left unchanged.

For a follow-up comparison, freeze a separate synthetic or consented holdout
set with app/layout families and device sizes absent from tuning. Label valid
crops or abstention, caption text and watermarks, each chat bubble or panel,
and any private UI such as handles and notifications. Break out per-family
IoU, worst protected region retention and worst private chrome remaining.
Review every clipped protected region, leak, and incorrect suggestion on
abstain cases. Report coverage, missed suggestions, false suggestions and
timeouts/errors separately, with counts. Sweep thresholds on a tuning set and
compare using the same held-out cases. Inspect previews after rounding to
rendered pixels as well as scoring the normalized geometry.

## Measure latency and resources

Run `pnpm exec vitest bench --run lib/media/auto-crop/layout.bench.ts`. Each
sample runs seven screenshots sequentially with the fixture PNGs already
generated. In one local run, layout-only averaged 20.9 ms per batch (p99
22.3 ms), and layout with injected OCR averaged 21.0 ms (p99 25.2 ms). These
times cover raster decode, layout, validation, and the injected coordinate
lookup in the OCR mode.

For process-level measurements, run each mode in a separate invocation using
`-t '^layout only$'` or `-t '^layout with injected OCR$'`. Prefix the command
with `/usr/bin/time -l` on macOS or `/usr/bin/time -v` on GNU/Linux to record
elapsed time, user/system CPU and peak RSS including runner overhead. Separate local macOS runs measured peak RSS of 222 MiB for layout only and
227 MiB with injected OCR, including Vitest and pnpm overhead. The two commands
used 3.67 s and 3.49 s of user plus system CPU respectively across warm-up and
all measured iterations. For deployment sizing, repeat on the target CPU and
container limits, logging
image dimensions and bytes. Measure per-image p50/p95/p99 from request to
preview and break out image fetch, EXIF normalization, layout, actual OCR
lookup or execution, and rendering. Report cold and warm runs, concurrency,
peak container memory, CPU time per image and timeout rate. A local OCR
process also needs separate peak memory, CPU and model-disk measurements.

## Integration contract decisions

- **Immich capture and jobs.** The Homestacks investigation identified
  normalized quadrilaterals in the Immich v3.4.2 preview OCR response. Jester's
  current Immich client flattens OCR into text. Extend its contract to retain
  validated geometry, confidence and preview geometry when available. Map each
  corner from the actual analyzed preview onto the EXIF-oriented original.
  Verify orientation, raster dimensions, resizing, padding and clipping for
  rotated, mirrored and HEIC sources before using the map. A missing or
  unverified transform makes that OCR geometry unavailable. Capture and persist
  it before Immich deletion can run, including duplicate imports and retries.
  Decide how a missing, pending or failed capture reaches a terminal state
  without blocking the existing verified-original deletion rules indefinitely.
  If using an async capture job, specify its payload, idempotency and ordering
  in the job contract. Select a coordinate storage location, provenance and
  retention policy so geometry stays bound to the matching source checksum.
  This can require an Immich type and API contract update, Prisma migration or
  object storage contract change, and job contract updates.
- **Request and editor.** Define an authenticated on-demand suggestion API,
  its validation and error/abstention semantics, source identity and freshness,
  and runtime settings if thresholds or rollout are configurable. Preview
  using the editor geometry and explicit application flow. If suggestions need
  to be queued, define job and response lifecycle separately. Reuse the
  editor's rectangle type once the branches can be integrated.
- **Missing OCR.** Evaluate local OCR for uploads and imports with unavailable
  geometry. An engine or sidecar would need its own runtime settings,
  dependencies, resource budget and, if applicable, a network/auth contract.
  A remote provider would also require endpoint and egress configuration.
  Any OpenRouter integration goes through `aiCall()`. The experiment makes
  zero external inference calls.
