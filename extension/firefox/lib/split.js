/**
 * Pure geometry for breaking a stacked image into separate memes.
 *
 * @typedef {{width: number, height: number, data: Uint8ClampedArray}} Pixels
 *   RGBA rows, as returned by CanvasRenderingContext2D.getImageData.
 * @typedef {{x: number, y: number, width: number, height: number}} Rect
 *   Integer pixel rectangle.
 * @typedef {{start: number, end: number}} Run  Rows [start, end).
 */

/** Per-channel distance that still counts as the same colour (JPEG noise). */
const COLOR_TOLERANCE = 18;
/** Share of a line that must match for it to count as blank. */
const UNIFORM_SHARE = 0.985;
/** Thinnest gap that suggests a cut, as a share of the width. */
const MIN_GAP_SHARE = 0.01;
/** Shortest panel a suggested cut may leave, as a share of the width. */
const MIN_PANEL_SHARE = 0.4;
/** Narrowest cut-to-cut distance the editor allows, in pixels. */
export const MIN_PANEL_PX = 8;

/**
 * Colour of one pixel with transparency flattened onto white.
 * @param {Uint8ClampedArray} data
 * @param {number} i byte offset of the pixel
 * @returns {[number, number, number]}
 */
function rgb(data, i) {
	const alpha = (data[i + 3] ?? 255) / 255;
	const flatten = (/** @type {number} */ c) =>
		Math.round(c * alpha + 255 * (1 - alpha));
	return [
		flatten(data[i] ?? 0),
		flatten(data[i + 1] ?? 0),
		flatten(data[i + 2] ?? 0),
	];
}

/**
 * @param {[number, number, number]} a
 * @param {[number, number, number]} b
 */
const close = (a, b) =>
	Math.abs(a[0] - b[0]) <= COLOR_TOLERANCE &&
	Math.abs(a[1] - b[1]) <= COLOR_TOLERANCE &&
	Math.abs(a[2] - b[2]) <= COLOR_TOLERANCE;

/**
 * The colour of a line of pixels if nearly all of them share it, else null.
 * @param {Pixels} pixels
 * @param {"row" | "column"} axis
 * @param {number} index row y or column x
 * @param {number} from first x (rows) or y (columns), inclusive
 * @param {number} to last x or y, exclusive
 * @returns {[number, number, number] | null}
 */
export function uniformLine(pixels, axis, index, from, to) {
	const offset = (/** @type {number} */ p) =>
		axis === "row"
			? (index * pixels.width + p) * 4
			: (p * pixels.width + index) * 4;
	const length = to - from;
	if (length <= 0) return null;
	const sum = [0, 0, 0];
	for (let p = from; p < to; p++) {
		const c = rgb(pixels.data, offset(p));
		sum[0] += c[0];
		sum[1] += c[1];
		sum[2] += c[2];
	}
	/** @type {[number, number, number]} */
	const mean = [sum[0] / length, sum[1] / length, sum[2] / length];
	let matching = 0;
	for (let p = from; p < to; p++) {
		if (close(rgb(pixels.data, offset(p)), mean)) matching++;
	}
	return matching / length >= UNIFORM_SHARE ? mean : null;
}

/**
 * Interior runs of blank rows, such as the gaps between memes stacked in one
 * image. Runs touching the top or bottom edge are borders, not separators.
 * @param {Pixels} pixels
 * @returns {Run[]}
 */
export function findSeparators(pixels) {
	const minGap = Math.max(3, Math.round(pixels.width * MIN_GAP_SHARE));
	/** @type {Run[]} */
	const runs = [];
	let start = -1;
	for (let y = 0; y <= pixels.height; y++) {
		const blank =
			y < pixels.height && uniformLine(pixels, "row", y, 0, pixels.width);
		if (blank && start < 0) start = y;
		if (!blank && start >= 0) {
			if (start > 0 && y < pixels.height && y - start >= minGap) {
				runs.push({ start, end: y });
			}
			start = -1;
		}
	}
	return runs;
}

/**
 * Suggested horizontal cuts, as fractions of the height, in the middle of
 * the widest separators that leave every panel reasonably tall. A cut that
 * would leave a short strip (a caption over its image) is skipped.
 * @param {Pixels} pixels
 * @returns {number[]}
 */
export function suggestCuts(pixels) {
	const minPanel = Math.max(MIN_PANEL_PX, pixels.width * MIN_PANEL_SHARE);
	const content = trimBorders(pixels, {
		x: 0,
		y: 0,
		width: pixels.width,
		height: pixels.height,
	});
	const top = content.y;
	const bottom = content.y + content.height;
	const candidates = findSeparators(pixels)
		.filter((run) => run.start > top && run.end < bottom)
		.sort((a, b) => b.end - b.start - (a.end - a.start));
	/** @type {number[]} */
	const accepted = [];
	for (const run of candidates) {
		const middle = Math.round((run.start + run.end) / 2);
		const edges = [top, ...accepted, bottom].sort((a, b) => a - b);
		const after = edges.findIndex((edge) => edge > middle);
		const above = edges[after - 1] ?? top;
		const below = edges[after] ?? bottom;
		if (middle - above >= minPanel && below - middle >= minPanel) {
			accepted.push(middle);
		}
	}
	return accepted.sort((a, b) => a - b).map((row) => row / pixels.height);
}

/**
 * Shrinks a rectangle past blank margins on every side, keeping at least
 * MIN_PANEL_PX in each direction. A side only trims when its whole edge
 * line is one colour, and stops when the colour changes.
 * @param {Pixels} pixels
 * @param {Rect} rect
 * @returns {Rect}
 */
export function trimBorders(pixels, rect) {
	let { x, y, width, height } = rect;
	const edge = (
		/** @type {"row" | "column"} */ axis,
		/** @type {number} */ index,
	) =>
		axis === "row"
			? uniformLine(pixels, "row", index, x, x + width)
			: uniformLine(pixels, "column", index, y, y + height);
	const shrink = (
		/** @type {"row" | "column"} */ axis,
		/** @type {() => number} */ index,
		/** @type {() => void} */ step,
		/** @type {() => number} */ size,
	) => {
		const color = edge(axis, index());
		if (!color) return;
		while (size() > MIN_PANEL_PX) {
			const line = edge(axis, index());
			if (!line || !close(line, color)) return;
			step();
		}
	};
	shrink(
		"row",
		() => y,
		() => {
			y++;
			height--;
		},
		() => height,
	);
	shrink(
		"row",
		() => y + height - 1,
		() => {
			height--;
		},
		() => height,
	);
	shrink(
		"column",
		() => x,
		() => {
			x++;
			width--;
		},
		() => width,
	);
	shrink(
		"column",
		() => x + width - 1,
		() => {
			width--;
		},
		() => width,
	);
	return { x, y, width, height };
}

/**
 * Full-width panels between sorted cuts given as fractions of the height.
 * Adjacent panels share each quantized boundary, so every row is kept.
 * @param {readonly number[]} cuts
 * @param {number} width
 * @param {number} height
 * @returns {Rect[]}
 */
export function panelsFromCuts(cuts, width, height) {
	const rows = [
		0,
		...[...cuts].sort((a, b) => a - b).map((cut) => Math.round(cut * height)),
		height,
	];
	/** @type {Rect[]} */
	const panels = [];
	for (let i = 0; i < rows.length - 1; i++) {
		const top = rows[i] ?? 0;
		const bottom = rows[i + 1] ?? height;
		if (bottom > top)
			panels.push({ x: 0, y: top, width, height: bottom - top });
	}
	return panels;
}

/**
 * Adds a cut unless it lands within MIN_PANEL_PX of an edge or another cut.
 * @param {readonly number[]} cuts
 * @param {number} cut fraction of the height
 * @param {number} height
 */
export function addCut(cuts, cut, height) {
	const minimum = MIN_PANEL_PX / height;
	if (cut < minimum || cut > 1 - minimum) return [...cuts];
	if (cuts.some((other) => Math.abs(other - cut) < minimum)) return [...cuts];
	return [...cuts, cut].sort((a, b) => a - b);
}

/**
 * Moves the cut at `index` to `cut`, clamped between its neighbours.
 * @param {readonly number[]} cuts sorted
 * @param {number} index
 * @param {number} cut
 * @param {number} height
 */
export function moveCut(cuts, index, cut, height) {
	const minimum = MIN_PANEL_PX / height;
	const low = (cuts[index - 1] ?? 0) + minimum;
	const high = (cuts[index + 1] ?? 1) - minimum;
	const next = [...cuts];
	next[index] = Math.min(high, Math.max(low, cut));
	return next;
}

/**
 * Scales a rectangle measured on a downsampled copy back to the source,
 * clamped to the source bounds.
 * @param {Rect} rect
 * @param {number} scale sample size / source size
 * @param {number} width source width
 * @param {number} height source height
 * @returns {Rect}
 */
export function scaleRect(rect, scale, width, height) {
	const x = Math.max(0, Math.round(rect.x / scale));
	const y = Math.max(0, Math.round(rect.y / scale));
	const right = Math.min(width, Math.round((rect.x + rect.width) / scale));
	const bottom = Math.min(height, Math.round((rect.y + rect.height) / scale));
	return {
		x,
		y,
		width: Math.max(1, right - x),
		height: Math.max(1, bottom - y),
	};
}

/**
 * Trims a source-space panel using the downsampled pixels. Returns the
 * panel unchanged when nothing was trimmed, so rounding never shaves rows.
 * @param {Pixels} pixels sample of the source
 * @param {Rect} panel in source pixels
 * @param {number} scale sample size / source size
 * @param {number} width source width
 * @param {number} height source height
 * @returns {Rect}
 */
export function trimPanel(pixels, panel, scale, width, height) {
	const x = Math.round(panel.x * scale);
	const y = Math.round(panel.y * scale);
	const sampled = {
		x,
		y,
		width: Math.max(
			1,
			Math.min(pixels.width, Math.round((panel.x + panel.width) * scale)) - x,
		),
		height: Math.max(
			1,
			Math.min(pixels.height, Math.round((panel.y + panel.height) * scale)) - y,
		),
	};
	const trimmed = trimBorders(pixels, sampled);
	if (
		trimmed.x === sampled.x &&
		trimmed.y === sampled.y &&
		trimmed.width === sampled.width &&
		trimmed.height === sampled.height
	) {
		return panel;
	}
	const scaled = scaleRect(trimmed, scale, width, height);
	// Keep the panel's own bounds where that side wasn't trimmed.
	const left = trimmed.x === sampled.x ? panel.x : scaled.x;
	const top = trimmed.y === sampled.y ? panel.y : scaled.y;
	const right =
		trimmed.x + trimmed.width === sampled.x + sampled.width
			? panel.x + panel.width
			: scaled.x + scaled.width;
	const bottom =
		trimmed.y + trimmed.height === sampled.y + sampled.height
			? panel.y + panel.height
			: scaled.y + scaled.height;
	return { x: left, y: top, width: right - left, height: bottom - top };
}
