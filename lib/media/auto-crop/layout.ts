import sharp from "sharp";
import { z } from "zod";
import type {
	AutoCropImage,
	AutoCropInference,
	AutoCropInferenceResult,
} from "./index";

const point = z.strictObject({
	x: z.number().min(0).max(1),
	y: z.number().min(0).max(1),
});

const textRegions = z.array(
	z.strictObject({
		/** Four corners in EXIF-oriented source space, with top-left origin. */
		quad: z.tuple([point, point, point, point]),
		confidence: z.number().min(0).max(1),
	}),
);

export type AutoCropTextRegion = z.infer<typeof textRegions>[number];
export type DetectAutoCropText = (
	image: AutoCropImage,
	signal?: AbortSignal,
) => Promise<readonly AutoCropTextRegion[]>;

const sampleHeight = 512;
const edgeColorDistance = 24;
const minimumBandFraction = 0.05;
const maximumBandFraction = 0.3;
const minimumTextConfidence = 0.7;
const layoutConfidence = 0.85;

/**
 * Experimental layout baseline for screenshots with solid, full-width bars.
 * At each boundary both outer columns must change together after a stable band.
 */
export function createLayoutAutoCropInference(
	detectText?: DetectAutoCropText,
): AutoCropInference {
	return (image, signal) => inferFromLayout(image, signal, detectText);
}

async function inferFromLayout(
	image: AutoCropImage,
	signal: AbortSignal | undefined,
	detectText: DetectAutoCropText | undefined,
): Promise<AutoCropInferenceResult> {
	signal?.throwIfAborted();
	const { data, info } = await sharp(image.bytes, { pages: 1 })
		.resize(sampleHeight, sampleHeight, {
			fit: "inside",
			kernel: "nearest",
			withoutEnlargement: true,
		})
		.toColourspace("srgb")
		.removeAlpha()
		.raw()
		.toBuffer({ resolveWithObject: true });
	signal?.throwIfAborted();

	const { width, height, channels } = info;
	function edgeBand(start: number, direction: number) {
		const minimum = Math.ceil(height * minimumBandFraction);
		const maximum = Math.floor(height * maximumBandFraction);
		for (let rows = 1; rows <= maximum; rows++) {
			const y = start + rows * direction;
			const changed = [0, width - 1].map((x) => {
				const reference = (start * width + x) * channels;
				const current = (y * width + x) * channels;
				return [0, 1, 2].some(
					(channel) =>
						Math.abs(
							data.readUInt8(current + channel) -
								data.readUInt8(reference + channel),
						) >= edgeColorDistance,
				);
			});
			if (changed.some(Boolean)) {
				return rows >= minimum && changed.every(Boolean) ? rows : 0;
			}
		}
		return 0;
	}

	const top = edgeBand(0, 1);
	const bottom = edgeBand(height - 1, -1);
	if (!top || !bottom) {
		return { kind: "abstention", reason: "no-clear-crop" };
	}
	const y = top / height;
	const maxY = (height - bottom) / height;

	if (detectText) {
		const output = await detectText(image, signal);
		signal?.throwIfAborted();
		const regions = textRegions.safeParse(output);
		if (!regions.success)
			return { kind: "abstention", reason: "low-confidence" };

		const wouldClipText = regions.data.some(({ confidence, quad }) => {
			const ys = quad.map(({ y }) => y);
			const min = Math.min(...ys);
			const max = Math.max(...ys);
			return (
				confidence >= minimumTextConfidence &&
				((min < y && y < max) || (min < maxY && maxY < max))
			);
		});
		if (wouldClipText) return { kind: "abstention", reason: "low-confidence" };
	}

	return {
		kind: "suggestion",
		crop: { x: 0, y, width: 1, height: maxY - y },
		confidence: layoutConfidence,
	};
}
