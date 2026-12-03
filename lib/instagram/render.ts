import sharp from "sharp";
import { computeEdgeMedianColor } from "./padding";

export { computeEdgeMedianColor } from "./padding";

import { db } from "@/lib/db";
import { renderSlideshow } from "@/lib/instagram/slideshow";
import { getObjectBytes, instagramKey, memeKey, putObject } from "@/lib/s3";

export const MIN_ASPECT_RATIO = 4 / 5; // 0.8
export const MAX_ASPECT_RATIO = 1.91; // 1.91:1
export const TARGET_WIDTH = 1080;

export type CanvasGeometry = {
	canvasWidth: number;
	canvasHeight: number;
	imageWidth: number;
	imageHeight: number;
	left: number;
	top: number;
	aspectRatio: number;
};

/**
 * Pure function: calculates target canvas dimensions and image placement
 * for Instagram rendition clamped to [4:5, 1.91:1].
 *
 * - Taller than 4:5 -> pad left and right to 4:5
 * - Wider than 1.91:1 -> pad top and bottom to 1.91:1
 * - Carousel items -> forced to targetRatio (first item's aspect ratio)
 */
export function targetCanvas(
	w: number,
	h: number,
	targetRatio?: number,
): CanvasGeometry {
	const rawRatio = w / h;
	const aspectRatio =
		targetRatio !== undefined
			? targetRatio
			: Math.max(MIN_ASPECT_RATIO, Math.min(MAX_ASPECT_RATIO, rawRatio));

	const canvasWidth = TARGET_WIDTH;
	const canvasHeight = Math.round(TARGET_WIDTH / aspectRatio);

	let imageWidth: number;
	let imageHeight: number;
	let left = 0;
	let top = 0;

	if (rawRatio < aspectRatio) {
		// Taller than target canvas aspect ratio -> fit height, pad left & right
		imageHeight = canvasHeight;
		imageWidth = Math.round(canvasHeight * rawRatio);
		left = Math.round((canvasWidth - imageWidth) / 2);
	} else if (rawRatio > aspectRatio) {
		// Wider than target canvas aspect ratio -> fit width, pad top & bottom
		imageWidth = canvasWidth;
		imageHeight = Math.round(canvasWidth / rawRatio);
		top = Math.round((canvasHeight - imageHeight) / 2);
	} else {
		// Exact match
		imageWidth = canvasWidth;
		imageHeight = canvasHeight;
	}

	return {
		canvasWidth,
		canvasHeight,
		imageWidth,
		imageHeight,
		left,
		top,
		aspectRatio,
	};
}

/**
 * Renders an image buffer to Instagram requirements:
 * Width 1080, aspect ratio clamped to [4:5, 1.91:1], edge median background padding,
 * sRGB JPEG q90, <= 8MB.
 */
export async function renderImageBuffer(
	sourceBuffer: Buffer | Uint8Array,
	targetRatio?: number,
): Promise<{ buffer: Buffer; geometry: CanvasGeometry }> {
	// Apply the EXIF orientation first so width and height are what viewers see.
	const { data: orientedBuffer, info: orientedInfo } = await sharp(sourceBuffer)
		.rotate()
		.toBuffer({ resolveWithObject: true });
	const origW = orientedInfo.width || TARGET_WIDTH;
	const origH = orientedInfo.height || TARGET_WIDTH;

	const geometry = targetCanvas(origW, origH, targetRatio);
	const bgColor = await computeEdgeMedianColor(orientedBuffer);

	const resizedImage = await sharp(orientedBuffer)
		.resize(geometry.imageWidth, geometry.imageHeight)
		.toBuffer();

	let quality = 90;
	let output: Buffer;
	const MAX_BYTES = 8 * 1024 * 1024; // 8 MB

	while (true) {
		output = await sharp({
			create: {
				width: geometry.canvasWidth,
				height: geometry.canvasHeight,
				channels: 3,
				background: bgColor,
			},
		})
			.composite([
				{
					input: resizedImage,
					left: geometry.left,
					top: geometry.top,
				},
			])
			.toColourspace("srgb")
			.jpeg({ quality })
			.toBuffer();

		if (output.length <= MAX_BYTES || quality <= 30) {
			break;
		}
		quality -= 10;
	}

	return { buffer: output, geometry };
}

/**
 * Renders each item in the post to S3: `ig/<postId>/<position>.jpg`.
 */
export async function renderPost(postId: string): Promise<string[]> {
	const post = await db().post.findUnique({
		where: { id: postId },
		include: {
			items: {
				include: { meme: true },
				orderBy: { position: "asc" },
			},
		},
	});

	if (!post) {
		throw new Error(`Post not found: ${postId}`);
	}
	if (post.items.length === 0) {
		throw new Error(`Post has no items: ${postId}`);
	}

	if (post.kind === "reel") return [await renderSlideshow(post)];

	const sourceBuffers: Buffer[] = [];
	for (const item of post.items) {
		const isHeic =
			item.meme.contentType === "image/heic" ||
			item.meme.contentType === "image/heif";
		const key = isHeic
			? memeKey(item.meme.id, "display")
			: memeKey(item.meme.id, "original", item.meme.contentType);

		const bytes = await getObjectBytes(key);
		sourceBuffers.push(Buffer.from(bytes));
	}

	let carouselRatio: number | undefined;
	if (post.items.length > 1) {
		const { info: meta0 } = await sharp(sourceBuffers[0])
			.rotate()
			.toBuffer({ resolveWithObject: true });
		const w0 = meta0.width || TARGET_WIDTH;
		const h0 = meta0.height || TARGET_WIDTH;
		carouselRatio = Math.max(
			MIN_ASPECT_RATIO,
			Math.min(MAX_ASPECT_RATIO, w0 / h0),
		);
	}

	const writtenKeys: string[] = [];

	for (const [i, item] of post.items.entries()) {
		const sourceBuf = sourceBuffers[i];
		if (!sourceBuf) continue;
		const { buffer } = await renderImageBuffer(sourceBuf, carouselRatio);
		const key = instagramKey(postId, item.position);
		await putObject(key, buffer, "image/jpeg");
		writtenKeys.push(key);
	}

	return writtenKeys;
}
