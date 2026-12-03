/** Content types Jester accepts for direct uploads (lib/s3.ts). */
export const UPLOAD_TYPES = [
	"image/jpeg",
	"image/png",
	"image/webp",
	"image/gif",
];

/** Jester's direct-upload limit (lib/s3.ts MAX_UPLOAD_BYTES). */
export const MAX_UPLOAD_BYTES = 25 * 1024 * 1024;

/**
 * Detects an image format from its first bytes. Sites often serve WebP or
 * AVIF under a misleading Content-Type, and the presigned PUT signs the type.
 * @param {Uint8Array} bytes
 * @returns {string | null}
 */
export function sniffImageType(bytes) {
	const ascii = (start, length) =>
		String.fromCharCode(...bytes.subarray(start, start + length));
	if (bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff)
		return "image/jpeg";
	if (ascii(0, 8) === "\x89PNG\r\n\x1a\n") return "image/png";
	if (ascii(0, 4) === "GIF8") return "image/gif";
	if (ascii(0, 4) === "RIFF" && ascii(8, 4) === "WEBP") return "image/webp";
	if (ascii(4, 4) === "ftyp") {
		const brand = ascii(8, 4);
		if (brand === "avif" || brand === "avis") return "image/avif";
		if (["heic", "heix", "mif1", "msf1"].includes(brand)) return "image/heic";
	}
	if (ascii(0, 2) === "BM") return "image/bmp";
	const head = ascii(0, Math.min(bytes.length, 256)).trimStart().toLowerCase();
	if (
		head.startsWith("<svg") ||
		(head.startsWith("<?xml") && head.includes("<svg"))
	)
		return "image/svg+xml";
	return null;
}

/**
 * Whether bytes of this type and size can go to Jester unchanged.
 * @param {string} type
 * @param {number} size
 */
export function isUploadable(type, size) {
	return UPLOAD_TYPES.includes(type) && size > 0 && size <= MAX_UPLOAD_BYTES;
}

/**
 * The format for a re-encoded image: keep lossless sources lossless and
 * photos as JPEG, so a split JPEG doesn't balloon into large PNGs.
 * @param {string} sourceType
 */
export function encodeTypeFor(sourceType) {
	return sourceType === "image/jpeg" ? "image/jpeg" : "image/png";
}

/**
 * Whether a GIF, APNG or WebP holds more than one frame. Re-encoding
 * through a canvas keeps only the first, so animations can't be split.
 * @param {Uint8Array} bytes
 */
export function isAnimated(bytes) {
	const type = sniffImageType(bytes);
	const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
	if (type === "image/webp") {
		// Extended WebP stores an animation flag in the VP8X feature byte.
		return (
			bytes.length > 20 &&
			String.fromCharCode(...bytes.subarray(12, 16)) === "VP8X" &&
			(bytes[20] & 0x02) !== 0
		);
	}
	if (type === "image/png") {
		// APNG's acTL chunk must come before the first IDAT.
		for (let offset = 8; offset + 8 <= bytes.length; ) {
			const length = view.getUint32(offset);
			const chunk = String.fromCharCode(
				...bytes.subarray(offset + 4, offset + 8),
			);
			if (chunk === "acTL") return true;
			if (chunk === "IDAT" || chunk === "IEND") return false;
			offset += 12 + length;
		}
		return false;
	}
	if (type === "image/gif") return countGifFrames(bytes) > 1;
	return false;
}

/** @param {Uint8Array} bytes */
function countGifFrames(bytes) {
	let frames = 0;
	let offset = 13;
	const flags = bytes[10] ?? 0;
	if (flags & 0x80) offset += 3 * 2 ** ((flags & 0x07) + 1);
	const skipSubBlocks = () => {
		while (offset < bytes.length) {
			const size = bytes[offset] ?? 0;
			offset += 1;
			if (size === 0) return;
			offset += size;
		}
	};
	while (offset < bytes.length) {
		const block = bytes[offset];
		if (block === 0x3b) break; // trailer
		if (block === 0x21) {
			offset += 2; // introducer and label
			skipSubBlocks();
		} else if (block === 0x2c) {
			frames += 1;
			if (frames > 1) return frames;
			const local = bytes[offset + 9] ?? 0;
			offset += 10;
			if (local & 0x80) offset += 3 * 2 ** ((local & 0x07) + 1);
			offset += 1; // LZW minimum code size
			skipSubBlocks();
		} else {
			break;
		}
	}
	return frames;
}
