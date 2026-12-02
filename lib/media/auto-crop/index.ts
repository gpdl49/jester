import { z } from "zod";

const unitInterval = z.number().min(0).max(1);

const cropSchema = z
	.strictObject({
		x: unitInterval,
		y: unitInterval,
		width: unitInterval.positive(),
		height: unitInterval.positive(),
	})
	.refine(({ x, y, width, height }) => x + width <= 1 && y + height <= 1);

/** Top-left origin on the EXIF-oriented image. The editor maps this to rendered pixels. */
export type NormalizedCrop = z.infer<typeof cropSchema>;

const inferenceSchema = z.discriminatedUnion("kind", [
	z.strictObject({
		kind: z.literal("suggestion"),
		crop: cropSchema,
		confidence: unitInterval,
	}),
	z.strictObject({
		kind: z.literal("abstention"),
		reason: z.enum(["already-cropped", "no-clear-crop", "low-confidence"]),
	}),
]);

export type AutoCropInferenceResult = z.infer<typeof inferenceSchema>;

export type AutoCropResult =
	| AutoCropInferenceResult
	| { kind: "abstention"; reason: "invalid-output" };

export interface AutoCropImage {
	/** Encoded bytes already EXIF-oriented, with no added padding or removed content. */
	readonly bytes: Uint8Array;
	readonly contentType: `image/${string}`;
}

export type AutoCropInference = (
	image: AutoCropImage,
	signal?: AbortSignal,
) => Promise<unknown>;

/** Call on demand. Consumers may preview, edit or discard the returned crop. */
export async function suggestAutoCrop(
	image: AutoCropImage,
	infer: AutoCropInference,
	options: { minimumConfidence: number; signal?: AbortSignal },
): Promise<AutoCropResult> {
	const threshold = unitInterval.parse(options.minimumConfidence);
	options.signal?.throwIfAborted();
	const output = await infer(image, options.signal);
	options.signal?.throwIfAborted();

	const parsed = inferenceSchema.safeParse(output);
	if (!parsed.success) {
		return { kind: "abstention", reason: "invalid-output" };
	}

	const result = parsed.data;
	if (result.kind === "suggestion") {
		const { crop, confidence } = result;
		if (crop.width === 1 && crop.height === 1) {
			return { kind: "abstention", reason: "no-clear-crop" };
		}
		if (confidence < threshold) {
			return { kind: "abstention", reason: "low-confidence" };
		}
	}
	return result;
}
