import sharp from "sharp";

/**
 * Calculates the median colour of the border pixels of an image.
 * Falls back to white on failure.
 */
export async function computeEdgeMedianColor(
	imageBuffer: Buffer | Uint8Array,
): Promise<{ r: number; g: number; b: number }> {
	try {
		const { data, info } = await sharp(imageBuffer)
			.resize(100, 100, { fit: "fill" })
			.raw()
			.toBuffer({ resolveWithObject: true });

		const rVals: number[] = [];
		const gVals: number[] = [];
		const bVals: number[] = [];

		const pushPixel = (idx: number) => {
			const r = data[idx];
			const g = data[idx + 1];
			const b = data[idx + 2];
			if (r !== undefined) rVals.push(r);
			if (g !== undefined) gVals.push(g);
			if (b !== undefined) bVals.push(b);
		};

		const { width, height, channels } = info;
		for (let x = 0; x < width; x++) {
			pushPixel(x * channels);
			pushPixel(((height - 1) * width + x) * channels);
		}

		for (let y = 1; y < height - 1; y++) {
			pushPixel(y * width * channels);
			pushPixel((y * width + width - 1) * channels);
		}

		const median = (arr: number[]) => {
			arr.sort((a, b) => a - b);
			return arr[Math.floor(arr.length / 2)] ?? 255;
		};

		return {
			r: median(rVals),
			g: median(gVals),
			b: median(bVals),
		};
	} catch {
		return { r: 255, g: 255, b: 255 };
	}
}
