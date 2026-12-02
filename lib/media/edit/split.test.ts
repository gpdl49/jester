import { describe, expect, it } from "vitest";
import { panelFilename, splitScreenshot, suggestSplitBoundary } from "./split";

const cutsAt = (positions: number[]) =>
	positions.map((position) => ({ position }));

describe("splitScreenshot", () => {
	it("rounds each boundary once and covers every row in order", () => {
		const { boundaries, panels } = splitScreenshot(
			cutsAt([0.25, 0.5, 0.75]),
			11,
		);
		expect(boundaries.map(({ row }) => row)).toEqual([3, 6, 8]);
		expect(panels).toEqual([
			{ top: 0, height: 3 },
			{ top: 3, height: 3 },
			{ top: 6, height: 2 },
			{ top: 8, height: 3 },
		]);
		expect(
			panels.flatMap(({ top, height }) =>
				Array.from({ length: height }, (_, row) => top + row),
			),
		).toEqual(Array.from({ length: 11 }, (_, row) => row));
		expect(panels.map((_, index) => panelFilename(index))).toEqual([
			"screenshot-part-01.png",
			"screenshot-part-02.png",
			"screenshot-part-03.png",
			"screenshot-part-04.png",
		]);
	});

	it.each([[0], [1], [0.26, 0.27], [0.8, 0.2], [NaN], [-0.5], [1.1]])(
		"rejects cuts that cannot leave ordered, nonempty panels (%o)",
		(...cuts) => {
			expect(() => splitScreenshot(cutsAt(cuts), 11)).toThrow(RangeError);
		},
	);

	it("offers a midpoint of the largest available panel", () => {
		expect(
			suggestSplitBoundary(splitScreenshot(cutsAt([0.25]), 20).panels),
		).toBe(12);
		expect(
			suggestSplitBoundary(splitScreenshot(cutsAt([0.5]), 2).panels),
		).toBeNull();
	});
});
