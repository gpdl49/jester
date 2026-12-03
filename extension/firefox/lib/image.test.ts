import { describe, expect, it } from "vitest";
import {
	encodeTypeFor,
	isAnimated,
	isUploadable,
	MAX_UPLOAD_BYTES,
	sniffImageType,
} from "./image.js";

const bytes = (...parts: (string | number[])[]) =>
	new Uint8Array(
		parts.flatMap((part) =>
			typeof part === "string" ? [...part].map((c) => c.charCodeAt(0)) : part,
		),
	);

const u32 = (n: number) => [
	n >>> 24,
	(n >>> 16) & 255,
	(n >>> 8) & 255,
	n & 255,
];
const pngChunk = (type: string, length = 0) =>
	bytes(u32(length), type, new Array(length).fill(0), [0, 0, 0, 0]);
const png = (...chunks: Uint8Array[]) =>
	new Uint8Array([
		...bytes("\x89PNG\r\n\x1a\n"),
		...chunks.flatMap((chunk) => [...chunk]),
	]);

/** A 1 × 1 GIF with `frames` image descriptors and no colour tables. */
function gif(frames: number) {
	const frame = [
		0x21,
		0xf9,
		4,
		0,
		0,
		0,
		0,
		0, // graphic control extension
		0x2c,
		0,
		0,
		0,
		0,
		1,
		0,
		1,
		0,
		0, // image descriptor
		2,
		2,
		0x4c,
		0x01,
		0, // LZW data
	];
	return bytes(
		"GIF89a",
		[1, 0, 1, 0, 0, 0, 0],
		new Array(frames).fill(frame).flat(),
		[0x3b],
	);
}

describe("sniffImageType", () => {
	it.each([
		[bytes([0xff, 0xd8, 0xff, 0xe0]), "image/jpeg"],
		[png(pngChunk("IHDR", 13)), "image/png"],
		[bytes("GIF89a"), "image/gif"],
		[bytes("RIFF", [0, 0, 0, 0], "WEBPVP8 "), "image/webp"],
		[bytes([0, 0, 0, 0x1c], "ftypavif"), "image/avif"],
		[bytes([0, 0, 0, 0x1c], "ftypheic"), "image/heic"],
		[bytes("BM"), "image/bmp"],
		[bytes('  <svg xmlns="http://www.w3.org/2000/svg">'), "image/svg+xml"],
		[bytes("<!doctype html>"), null],
	])("detects %#", (input, type) => {
		expect(sniffImageType(input)).toBe(type);
	});
});

describe("isUploadable", () => {
	it("accepts Jester's formats within the limit", () => {
		expect(isUploadable("image/webp", 1000)).toBe(true);
		expect(isUploadable("image/webp", MAX_UPLOAD_BYTES + 1)).toBe(false);
		expect(isUploadable("image/avif", 1000)).toBe(false);
		expect(isUploadable("image/png", 0)).toBe(false);
	});
});

describe("encodeTypeFor", () => {
	it("keeps photos as JPEG and everything else lossless", () => {
		expect(encodeTypeFor("image/jpeg")).toBe("image/jpeg");
		expect(encodeTypeFor("image/webp")).toBe("image/png");
		expect(encodeTypeFor("image/avif")).toBe("image/png");
	});
});

describe("isAnimated", () => {
	it("counts GIF frames", () => {
		expect(isAnimated(gif(1))).toBe(false);
		expect(isAnimated(gif(2))).toBe(true);
	});

	it("finds an APNG control chunk before the image data", () => {
		expect(
			isAnimated(
				png(pngChunk("IHDR", 13), pngChunk("acTL", 8), pngChunk("IDAT")),
			),
		).toBe(true);
		expect(
			isAnimated(
				png(pngChunk("IHDR", 13), pngChunk("IDAT"), pngChunk("acTL", 8)),
			),
		).toBe(false);
	});

	it("reads the WebP animation flag", () => {
		const webp = (flags: number) =>
			bytes("RIFF", [0, 0, 0, 0], "WEBPVP8X", [10, 0, 0, 0, flags, 0, 0, 0]);
		expect(isAnimated(webp(0x02))).toBe(true);
		expect(isAnimated(webp(0x10))).toBe(false);
	});

	it("treats JPEG as still", () => {
		expect(isAnimated(bytes([0xff, 0xd8, 0xff]))).toBe(false);
	});
});
