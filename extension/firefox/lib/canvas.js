import {
	encodeTypeFor,
	isUploadable,
	MAX_UPLOAD_BYTES,
	sniffImageType,
} from "./image.js";

/** Largest sample analysed for separators and borders, in pixels. */
const SAMPLE_PIXELS = 4_000_000;

/**
 * Decodes any image the browser can show, including SVG, with EXIF
 * orientation applied.
 * @param {Blob} blob
 * @returns {Promise<ImageBitmap>}
 */
export async function decode(blob) {
	try {
		return await createImageBitmap(blob, { imageOrientation: "from-image" });
	} catch {
		const url = URL.createObjectURL(blob);
		try {
			const image = new Image();
			image.src = url;
			await image.decode();
			return await createImageBitmap(image);
		} finally {
			URL.revokeObjectURL(url);
		}
	}
}

/**
 * RGBA pixels of a downsampled copy for analysis, and its scale.
 * @param {ImageBitmap} image
 */
export function sample(image) {
	const scale = Math.min(
		1,
		Math.sqrt(SAMPLE_PIXELS / (image.width * image.height)),
	);
	const width = Math.max(1, Math.round(image.width * scale));
	const height = Math.max(1, Math.round(image.height * scale));
	const canvas = new OffscreenCanvas(width, height);
	const context = canvas.getContext("2d", { willReadFrequently: true });
	if (!context) throw new Error("Couldn’t create an image canvas.");
	context.drawImage(image, 0, 0, width, height);
	return {
		pixels: context.getImageData(0, 0, width, height),
		scale: width / image.width,
	};
}

/**
 * Encodes part of an image, falling back to JPEG if PNG is over the limit.
 * @param {ImageBitmap} image
 * @param {{x: number, y: number, width: number, height: number}} rect
 * @param {string} sourceType
 * @returns {Promise<Blob>}
 */
export async function encode(image, rect, sourceType) {
	const canvas = new OffscreenCanvas(rect.width, rect.height);
	const context = canvas.getContext("2d");
	if (!context) throw new Error("Couldn’t create an image canvas.");
	const type = encodeTypeFor(sourceType);
	if (type === "image/jpeg") {
		context.fillStyle = "#fff";
		context.fillRect(0, 0, rect.width, rect.height);
	}
	context.drawImage(
		image,
		rect.x,
		rect.y,
		rect.width,
		rect.height,
		0,
		0,
		rect.width,
		rect.height,
	);
	let blob = await canvas.convertToBlob({ type, quality: 0.92 });
	for (const quality of [0.9, 0.8, 0.7]) {
		if (blob.size <= MAX_UPLOAD_BYTES) break;
		if (type !== "image/jpeg") {
			context.globalCompositeOperation = "destination-over";
			context.fillStyle = "#fff";
			context.fillRect(0, 0, rect.width, rect.height);
		}
		blob = await canvas.convertToBlob({ type: "image/jpeg", quality });
	}
	return blob;
}

/**
 * The whole image in a form Jester accepts: the original bytes when
 * possible (keeps GIF animation and avoids re-compression), else a PNG or
 * JPEG re-encode (AVIF, SVG, BMP, oversized files).
 * @param {Blob} blob with a sniffed type
 */
export async function wholeImage(blob) {
	if (isUploadable(blob.type, blob.size)) return blob;
	const image = await decode(blob);
	try {
		return await encode(
			image,
			{ x: 0, y: 0, width: image.width, height: image.height },
			blob.type,
		);
	} finally {
		image.close();
	}
}

/**
 * Wraps fetched bytes in a Blob typed by their content, not their header.
 * @param {ArrayBuffer} bytes
 * @param {string} [headerType]
 */
export function typedBlob(bytes, headerType = "") {
	const type =
		sniffImageType(new Uint8Array(bytes)) ?? headerType.split(";")[0];
	return new Blob([bytes], { type: type ?? "" });
}
