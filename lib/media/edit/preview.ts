import { type NormalizedCrop, normalizedCropToPixels } from "./geometry";

export type ImageCaption = {
	text: string;
	/** Fractions of the available horizontal and vertical travel in the crop. */
	x: number;
	y: number;
};

export const MAX_IMAGE_CAPTIONS = 4;
export const MAX_IMAGE_CAPTION_LENGTH = 240;

export function drawEditPreview(
	canvas: HTMLCanvasElement,
	image: HTMLImageElement,
	crop: NormalizedCrop,
	captions: readonly ImageCaption[],
) {
	const { left, top, width, height } = normalizedCropToPixels(
		crop,
		image.naturalWidth,
		image.naturalHeight,
	);
	canvas.width = width;
	canvas.height = height;
	const ctx = canvas.getContext("2d");
	if (!ctx) throw new Error("Canvas preview is unavailable");

	ctx.drawImage(image, left, top, width, height, 0, 0, width, height);
	const shortSide = Math.min(width, height);
	const margin = shortSide * 0.045;
	const maxWidth = width - 2 * margin;
	ctx.textBaseline = "middle";
	ctx.lineJoin = "round";
	ctx.strokeStyle = "#000";
	ctx.fillStyle = "#fff";

	for (const caption of captions) {
		const lines = caption.text.trim().split(/\r?\n/);
		if (!lines[0]) continue;
		const fontSize = Math.max(
			1,
			Math.min(shortSide * 0.09, (height - 2 * margin) / (1.2 * lines.length)),
		);
		const lineHeight = fontSize * 1.2;
		ctx.font = `900 ${fontSize}px system-ui, sans-serif`;
		ctx.lineWidth = fontSize * 0.14;
		ctx.textAlign = "center";
		const blockWidth = Math.min(
			maxWidth,
			Math.max(...lines.map((line) => ctx.measureText(line).width)),
		);
		const center =
			margin + blockWidth / 2 + (maxWidth - blockWidth) * caption.x;
		const top =
			margin +
			Math.max(0, height - 2 * margin - lines.length * lineHeight) * caption.y;

		for (const [index, line] of lines.entries()) {
			const baseline = top + (index + 0.5) * lineHeight;
			ctx.strokeText(line, center, baseline, maxWidth);
			ctx.fillText(line, center, baseline, maxWidth);
		}
	}
}
