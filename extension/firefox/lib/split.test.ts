import { describe, expect, it } from "vitest";
import {
	addCut,
	findSeparators,
	MIN_PANEL_PX,
	moveCut,
	panelsFromCuts,
	scaleRect,
	suggestCuts,
	trimBorders,
	trimPanel,
} from "./split.js";

type Color = [number, number, number];
const WHITE: Color = [255, 255, 255];
const BLACK: Color = [0, 0, 0];

/** Deterministic busy pixels, like a photo. */
function noise(x: number, y: number): Color {
	const v = (x * 73856093) ^ (y * 19349663);
	return [v & 255, (v >> 8) & 255, (v >> 16) & 255];
}

function image(
	width: number,
	height: number,
	paint: (x: number, y: number) => Color,
) {
	const data = new Uint8ClampedArray(width * height * 4);
	for (let y = 0; y < height; y++) {
		for (let x = 0; x < width; x++) {
			const [r, g, b] = paint(x, y);
			data.set([r, g, b, 255], (y * width + x) * 4);
		}
	}
	return { width, height, data };
}

/** White page with busy blocks spanning the given row ranges. */
function stacked(
	width: number,
	height: number,
	blocks: [number, number][],
	margin = 0,
) {
	return image(width, height, (x, y) =>
		x >= margin &&
		x < width - margin &&
		blocks.some(([top, bottom]) => y >= top && y < bottom)
			? noise(x, y)
			: WHITE,
	);
}

describe("findSeparators", () => {
	it("finds interior blank runs and ignores the edges", () => {
		const pixels = stacked(100, 300, [
			[10, 140],
			[160, 290],
		]);
		expect(findSeparators(pixels)).toEqual([{ start: 140, end: 160 }]);
	});

	it("ignores gaps thinner than the minimum", () => {
		const pixels = stacked(400, 300, [
			[0, 150],
			[152, 300],
		]);
		expect(findSeparators(pixels)).toEqual([]);
	});

	it("treats transparent rows as blank", () => {
		const pixels = image(50, 100, (x, y) => noise(x, y));
		for (let y = 40; y < 60; y++) {
			for (let x = 0; x < 50; x++) pixels.data[(y * 50 + x) * 4 + 3] = 0;
		}
		expect(findSeparators(pixels)).toEqual([{ start: 40, end: 60 }]);
	});
});

describe("suggestCuts", () => {
	it("cuts stacked memes in the middle of each gap", () => {
		const pixels = stacked(100, 400, [
			[20, 120],
			[140, 260],
			[290, 380],
		]);
		expect(suggestCuts(pixels)).toEqual([130 / 400, 275 / 400]);
	});

	it("leaves a caption above its image alone", () => {
		const pixels = stacked(200, 260, [
			[10, 40],
			[60, 250],
		]);
		expect(suggestCuts(pixels)).toEqual([]);
	});

	it("suggests nothing for a single busy image", () => {
		expect(suggestCuts(image(80, 200, noise))).toEqual([]);
	});

	it("keeps the widest gap when two gaps are too close", () => {
		const pixels = stacked(100, 400, [
			[0, 150],
			[160, 175],
			[205, 400],
		]);
		expect(suggestCuts(pixels)).toEqual([190 / 400]);
	});
});

describe("trimBorders", () => {
	it("removes uniform margins on every side", () => {
		const pixels = image(100, 80, (x, y) =>
			x >= 10 && x < 90 && y >= 5 && y < 70 ? noise(x, y) : WHITE,
		);
		expect(trimBorders(pixels, { x: 0, y: 0, width: 100, height: 80 })).toEqual(
			{ x: 10, y: 5, width: 80, height: 65 },
		);
	});

	it("stops where the border colour changes", () => {
		// A black letterbox inside a white margin keeps the black part.
		const pixels = image(60, 60, (x, y) => {
			if (y < 5) return WHITE;
			if (y < 15) return BLACK;
			return noise(x, y);
		});
		expect(trimBorders(pixels, { x: 0, y: 0, width: 60, height: 60 }).y).toBe(
			5,
		);
	});

	it("leaves busy edges alone", () => {
		const pixels = image(40, 40, noise);
		const rect = { x: 0, y: 0, width: 40, height: 40 };
		expect(trimBorders(pixels, rect)).toEqual(rect);
	});

	it("never trims below the minimum size", () => {
		const pixels = image(40, 40, () => WHITE);
		const trimmed = trimBorders(pixels, { x: 0, y: 0, width: 40, height: 40 });
		expect(trimmed.width).toBe(MIN_PANEL_PX);
		expect(trimmed.height).toBe(MIN_PANEL_PX);
	});
});

describe("panelsFromCuts", () => {
	it("tiles every row", () => {
		expect(panelsFromCuts([0.75, 0.25], 10, 101)).toEqual([
			{ x: 0, y: 0, width: 10, height: 25 },
			{ x: 0, y: 25, width: 10, height: 51 },
			{ x: 0, y: 76, width: 10, height: 25 },
		]);
	});

	it("returns the whole image without cuts", () => {
		expect(panelsFromCuts([], 10, 20)).toEqual([
			{ x: 0, y: 0, width: 10, height: 20 },
		]);
	});
});

describe("cut editing", () => {
	it("adds cuts in order and rejects ones too close to an edge or cut", () => {
		let cuts = addCut([], 0.6, 1000);
		cuts = addCut(cuts, 0.2, 1000);
		expect(cuts).toEqual([0.2, 0.6]);
		expect(addCut(cuts, 0.605, 1000)).toEqual(cuts);
		expect(addCut(cuts, 0.001, 1000)).toEqual(cuts);
		expect(addCut(cuts, 0.999, 1000)).toEqual(cuts);
	});

	it("clamps a moved cut between its neighbours", () => {
		const [, moved] = moveCut([0.2, 0.6], 1, 0.1, 1000);
		expect(moved).toBeCloseTo(0.208);
		expect(moveCut([0.2, 0.6], 0, -1, 1000)).toEqual([0.008, 0.6]);
		expect(moveCut([0.2, 0.6], 1, 2, 1000)).toEqual([0.2, 0.992]);
	});
});

describe("scaling", () => {
	it("maps a sampled rectangle back to the source and clamps it", () => {
		expect(
			scaleRect({ x: 5, y: 10, width: 40, height: 50 }, 0.5, 90, 200),
		).toEqual({ x: 10, y: 20, width: 80, height: 100 });
	});

	it("trims a panel on the sample and keeps untrimmed edges exact", () => {
		// Source 200 × 400, sampled at half size; the panel's top 20 source
		// rows and right 30 source columns are blank.
		const sample = image(100, 200, (x, y) =>
			y >= 60 && x < 85 ? noise(x, y) : WHITE,
		);
		const panel = { x: 0, y: 101, width: 200, height: 299 };
		expect(trimPanel(sample, panel, 0.5, 200, 400)).toEqual({
			x: 0,
			y: 120,
			width: 170,
			height: 280,
		});
	});

	it("returns an untrimmed panel unchanged", () => {
		const sample = image(50, 50, noise);
		const panel = { x: 0, y: 33, width: 99, height: 67 };
		expect(trimPanel(sample, panel, 0.5, 99, 100)).toBe(panel);
	});
});
