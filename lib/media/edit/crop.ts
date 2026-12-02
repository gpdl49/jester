import sharp from "sharp";
import { type NormalizedCrop, normalizedCropToPixels } from "./geometry";

/** Decode a still frame, apply EXIF orientation, then extract the crop. */
export async function cropImage(
	source: Buffer | Uint8Array,
	crop: NormalizedCrop,
) {
	// Materialize the oriented pixels first so extraction is always defined
	// in the output coordinate space, including mirrored EXIF orientations.
	const { data, info } = await sharp(source, { pages: 1 })
		.autoOrient()
		.toColourspace("srgb")
		.raw()
		.toBuffer({ resolveWithObject: true });
	const pixels = normalizedCropToPixels(crop, info.width, info.height);
	return sharp(data, {
		raw: { width: info.width, height: info.height, channels: info.channels },
	})
		.extract(pixels)
		.png()
		.toBuffer();
}
