import { describe, expect, it } from "vitest";
import { FULL_CROP, normalizedCropToPixels } from "./geometry";

describe("normalizedCropToPixels", () => {
	it("covers the complete oriented image at full frame", () => {
		expect(normalizedCropToPixels(FULL_CROP, 31, 47)).toEqual({
			left: 0,
			top: 0,
			width: 31,
			height: 47,
		});
	});

	it("covers fractional edges and clamps the last pixel", () => {
		expect(
			normalizedCropToPixels(
				{ x: 0.91, y: 0.12, width: 0.09, height: 0.41 },
				11,
				9,
			),
		).toEqual({
			left: 10,
			top: 1,
			width: 1,
			height: 4,
		});
	});

	it("does not add a pixel from arithmetic noise on an exact edge", () => {
		expect(
			normalizedCropToPixels(
				{ x: 0.1, y: 0.1, width: 0.2, height: 0.2 },
				100,
				100,
			),
		).toEqual({
			left: 10,
			top: 10,
			width: 20,
			height: 20,
		});
	});

	it.each([
		{ x: -0.01 },
		{ y: NaN },
		{ width: 0 },
		{ height: 0 },
		{ x: 0.5 },
		{ height: Infinity },
	])("rejects invalid rectangles %o", (patch) => {
		expect(() =>
			normalizedCropToPixels({ ...FULL_CROP, ...patch }, 100, 100),
		).toThrow(RangeError);
	});

	it("rejects invalid image dimensions", () => {
		expect(() => normalizedCropToPixels(FULL_CROP, 0, 100)).toThrow(RangeError);
	});
});
