/** The rectangle is measured on the EXIF-oriented image from its top left. */
export type NormalizedCrop = {
	x: number;
	y: number;
	width: number;
	height: number;
};

export const FULL_CROP: Readonly<NormalizedCrop> = {
	x: 0,
	y: 0,
	width: 1,
	height: 1,
};

/** Cover each touched pixel, using an exclusive right and bottom edge. */
export function normalizedCropToPixels(
	crop: NormalizedCrop,
	imageWidth: number,
	imageHeight: number,
) {
	const { x, y, width, height } = crop;
	const right = x + width;
	const bottom = y + height;
	if (
		![x, y, width, height].every(Number.isFinite) ||
		x < 0 ||
		y < 0 ||
		x >= 1 ||
		y >= 1 ||
		width <= 0 ||
		height <= 0 ||
		right > 1 + Number.EPSILON ||
		bottom > 1 + Number.EPSILON
	) {
		throw new RangeError("Crop must be a positive rectangle inside the image");
	}
	if (
		!Number.isSafeInteger(imageWidth) ||
		!Number.isSafeInteger(imageHeight) ||
		imageWidth < 1 ||
		imageHeight < 1
	) {
		throw new RangeError("Image dimensions must be positive integers");
	}

	// Snap arithmetic noise near integer boundaries, e.g. (0.1 + 0.2) * 100.
	const snap = (edge: number, size: number) => {
		const pixel = edge * size;
		const integer = Math.round(pixel);
		return Math.abs(pixel - integer) <= Number.EPSILON * size ? integer : pixel;
	};
	const left = Math.min(imageWidth - 1, Math.floor(snap(x, imageWidth)));
	const top = Math.min(imageHeight - 1, Math.floor(snap(y, imageHeight)));
	return {
		left,
		top,
		width: Math.max(
			1,
			Math.min(imageWidth, Math.ceil(snap(right, imageWidth))) - left,
		),
		height: Math.max(
			1,
			Math.min(imageHeight, Math.ceil(snap(bottom, imageHeight))) - top,
		),
	};
}
