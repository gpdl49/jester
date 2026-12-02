/** A horizontal cut is a fraction of the EXIF-oriented source height. */
export type SplitPanel = {
	top: number;
	height: number;
};

/** Quantize each shared boundary once so adjacent panels tile every source row. */
export function splitScreenshot<T extends { position: number }>(
	cuts: readonly T[],
	height: number,
) {
	if (!Number.isSafeInteger(height) || height < 1) {
		throw new RangeError("Image height must be a positive integer");
	}
	const boundaries = cuts.map((cut) => ({
		...cut,
		row: Math.round(cut.position * height),
	}));
	const edges = [0, ...boundaries.map(({ row }) => row), height];
	const panels = edges.slice(0, -1).map((top, index): SplitPanel => {
		const bottom = edges[index + 1];
		if (bottom === undefined || !Number.isFinite(bottom) || bottom <= top) {
			throw new RangeError("Cuts must leave at least one row in each panel");
		}
		return { top, height: bottom - top };
	});
	return { boundaries, panels };
}

export function suggestSplitBoundary(panels: readonly SplitPanel[]) {
	let largest: SplitPanel | undefined;
	for (const panel of panels) {
		if (!largest || panel.height > largest.height) largest = panel;
	}
	if (!largest || largest.height < 2) return null;
	return largest.top + Math.floor(largest.height / 2);
}

export function panelFilename(position: number) {
	return `screenshot-part-${String(position + 1).padStart(2, "0")}.png`;
}
