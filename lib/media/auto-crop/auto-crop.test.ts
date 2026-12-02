import sharp from "sharp";
import { describe, expect, it, vi } from "vitest";
import { scoreAutoCrop } from "./evaluation";
import { loadAutoCropFixtures } from "./fixtures";
import { type AutoCropImage, suggestAutoCrop } from "./index";
import { createLayoutAutoCropInference } from "./layout";

const minimumConfidence = 0.8;
const options = { minimumConfidence };
const image: AutoCropImage = {
	bytes: new Uint8Array(),
	contentType: "image/png",
};
const crop = { x: 0.125, y: 0.125, width: 0.75, height: 0.75 };
const suggestion = { kind: "suggestion", crop, confidence: 0.8 } as const;

describe("suggestAutoCrop", () => {
	it("forwards the oriented input and cancellation signal on demand", async () => {
		const infer = vi.fn(async () => suggestion);
		const signal = new AbortController().signal;
		await expect(
			suggestAutoCrop(image, infer, { ...options, signal }),
		).resolves.toEqual(suggestion);
		expect(infer).toHaveBeenCalledExactlyOnceWith(image, signal);
	});

	it.each([
		{ ...suggestion, crop: { ...crop, x: -0.1 } },
		{ ...suggestion, crop: { ...crop, width: 0 } },
		{ ...suggestion, crop: { ...crop, x: 0.5 } },
		{ ...suggestion, crop: { ...crop, height: 0.9 } },
		{ ...suggestion, crop: { ...crop, y: Number.NaN } },
		{ ...suggestion, confidence: Number.POSITIVE_INFINITY },
		{ ...suggestion, confidence: 1.01 },
		{ kind: "abstention", reason: "unknown" },
		{ kind: "abstention", reason: "no-clear-crop", crop },
		null,
	])("abstains on invalid inference output (%j)", async (output) => {
		await expect(
			suggestAutoCrop(image, async () => output, options),
		).resolves.toEqual({
			kind: "abstention",
			reason: "invalid-output",
		});
	});

	it("abstains for a full-image rectangle and accepts crops flush with an edge", async () => {
		await expect(
			suggestAutoCrop(
				image,
				async () => ({
					...suggestion,
					crop: { x: 0, y: 0, width: 1, height: 1 },
				}),
				options,
			),
		).resolves.toEqual({ kind: "abstention", reason: "no-clear-crop" });

		const edge = {
			...suggestion,
			crop: { x: 0.25, y: 0, width: 0.75, height: 1 },
		};
		await expect(
			suggestAutoCrop(image, async () => edge, options),
		).resolves.toEqual(edge);
	});

	it("rejects an invalid minimum confidence before calling inference", async () => {
		const infer = vi.fn();
		await expect(
			suggestAutoCrop(image, infer, { minimumConfidence: -1 }),
		).rejects.toThrow();
		expect(infer).not.toHaveBeenCalled();
	});

	it("propagates inference failures to the caller", async () => {
		const failure = new Error("Inference unavailable");
		await expect(
			suggestAutoCrop(
				image,
				async () => {
					throw failure;
				},
				options,
			),
		).rejects.toBe(failure);
	});

	it("stops before inference when already cancelled and discards late results", async () => {
		const reason = new Error("Preview dismissed");
		const controller = new AbortController();
		const infer = vi.fn(async () => suggestion);
		controller.abort(reason);
		await expect(
			suggestAutoCrop(image, infer, { ...options, signal: controller.signal }),
		).rejects.toBe(reason);
		expect(infer).not.toHaveBeenCalled();

		const running = new AbortController();
		await expect(
			suggestAutoCrop(
				image,
				async () => {
					running.abort(reason);
					return suggestion;
				},
				{ ...options, signal: running.signal },
			),
		).rejects.toBe(reason);
	});
});

const fixtures = await loadAutoCropFixtures();

describe("synthetic screenshot evaluation", () => {
	it.each(fixtures)(
		"$id accepts the labeled response from fake inference",
		async ({ image, expected }) => {
			await expect(sharp(image.bytes).metadata()).resolves.toMatchObject({
				format: "png",
				width: 512,
				height: 1024,
			});
			const result = await suggestAutoCrop(
				image,
				async () => {
					if (expected.kind === "suggestion") {
						return {
							kind: "suggestion",
							crop: expected.crop,
							confidence: 0.95,
						};
					}
					if (expected.reason === "low-confidence") {
						return { ...suggestion, confidence: 0.4 };
					}
					return { kind: "abstention", reason: expected.reason };
				},
				options,
			);
			const score = scoreAutoCrop(expected, result);
			if (expected.kind === "abstention") {
				expect(score).toEqual({ outcome: "abstained", reasonMatches: true });
			} else {
				expect(score).toEqual({
					outcome: "suggested",
					iou: 1,
					retention: expected.retain.map(({ label }) => ({
						label,
						fraction: 1,
					})),
					chromeRemaining: expected.remove.map(({ label }) => ({
						label,
						fraction: 0,
					})),
				});
			}
		},
	);

	it("reports a lost caption and watermark even when overlap is high", () => {
		const fixture = fixtures.find(
			({ id }) => id === "light-feed-with-caption-and-watermark",
		);
		if (fixture?.expected.kind !== "suggestion")
			throw new Error("Feed fixture missing");
		const { expected } = fixture;
		const clippedCrop = {
			...expected.crop,
			height: expected.crop.height - 128 / 1024,
		};
		const score = scoreAutoCrop(expected, { ...suggestion, crop: clippedCrop });
		expect(score).toMatchObject({
			outcome: "suggested",
			retention: [
				{ label: "headline", fraction: 1 },
				{ label: "embedded caption", fraction: 0 },
				{ label: "watermark", fraction: 0 },
			],
		});
		if (score.outcome !== "suggested")
			throw new Error("Expected overlap score");
		expect(score.iou).toBeGreaterThan(0.8);
	});

	it("measures partial chrome retention separately from content retention", () => {
		const fixture = fixtures.find(({ id }) => id === "chat-as-meme");
		if (fixture?.expected.kind !== "suggestion")
			throw new Error("Chat fixture missing");
		const { expected } = fixture;
		const looseCrop = {
			...expected.crop,
			y: 0,
			height: expected.crop.y + expected.crop.height,
		};
		expect(
			scoreAutoCrop(expected, { ...suggestion, crop: looseCrop }),
		).toMatchObject({
			outcome: "suggested",
			retention: [{ fraction: 1 }, { fraction: 1 }],
			chromeRemaining: [{ fraction: 1 }, { fraction: 0 }],
		});
	});

	it("distinguishes false suggestions, missed suggestions, and invalid output", () => {
		const feed = fixtures.find(
			({ id }) => id === "light-feed-with-caption-and-watermark",
		);
		const cropped = fixtures.find(({ id }) => id === "already-cropped");
		if (!feed || !cropped) throw new Error("Expected fixtures missing");
		expect(scoreAutoCrop(cropped.expected, suggestion)).toEqual({
			outcome: "unexpected-suggestion",
			retention: [],
		});
		expect(
			scoreAutoCrop(feed.expected, {
				kind: "abstention",
				reason: "no-clear-crop",
			}),
		).toEqual({
			outcome: "missed-suggestion",
			reason: "no-clear-crop",
		});
		expect(
			scoreAutoCrop(cropped.expected, {
				kind: "abstention",
				reason: "invalid-output",
			}),
		).toEqual({
			outcome: "invalid-output",
		});
	});
});

describe("layout baseline with and without injected OCR coordinates", () => {
	it.each(fixtures)(
		"$id compares both modes against the labels",
		async ({ id, image, expected, textRegions }) => {
			const detectText = vi.fn(async () => textRegions);
			const layout = await suggestAutoCrop(
				image,
				createLayoutAutoCropInference(),
				options,
			);
			const withOcr = await suggestAutoCrop(
				image,
				createLayoutAutoCropInference(detectText),
				options,
			);
			const layoutScore = scoreAutoCrop(expected, layout);
			const ocrScore = scoreAutoCrop(expected, withOcr);

			if (id === "caption-straddles-apparent-footer") {
				expect(layoutScore).toEqual({
					outcome: "unexpected-suggestion",
					retention: [{ label: "straddling caption", fraction: 0.5 }],
				});
				expect(ocrScore).toEqual({ outcome: "abstained", reasonMatches: true });
				expect(detectText).toHaveBeenCalledExactlyOnceWith(image, undefined);
			} else if (id === "holdout-caption-entirely-in-apparent-footer") {
				expect(layoutScore).toEqual({
					outcome: "unexpected-suggestion",
					retention: [{ label: "detached caption", fraction: 0 }],
				});
				expect(ocrScore).toEqual(layoutScore);
			} else if (expected.kind === "abstention") {
				expect(layoutScore.outcome).toBe("abstained");
				expect(ocrScore).toEqual(layoutScore);
				expect(detectText).not.toHaveBeenCalled();
			} else {
				expect(layoutScore).toEqual({
					outcome: "suggested",
					iou: 1,
					retention: expected.retain.map(({ label }) => ({
						label,
						fraction: 1,
					})),
					chromeRemaining: expected.remove.map(({ label }) => ({
						label,
						fraction: 0,
					})),
				});
				expect(ocrScore).toEqual(layoutScore);
				expect(detectText).toHaveBeenCalledExactlyOnceWith(image, undefined);
			}
		},
	);
});
