import { readFileSync } from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import manifest from "@/app/manifest";

const root = path.resolve(import.meta.dirname, "..");

// Width, height, bit depth and color type from a PNG's IHDR chunk.
function pngHeader(file: string) {
	const data = readFileSync(path.join(root, file));
	expect(data.subarray(1, 4).toString("latin1")).toBe("PNG");
	expect(data.subarray(12, 16).toString("latin1")).toBe("IHDR");
	return {
		width: data.readUInt32BE(16),
		height: data.readUInt32BE(20),
		depth: data[24],
		color: data[25],
	};
}

const opaqueRgb = (size: number) => ({
	width: size,
	height: size,
	depth: 8,
	color: 2,
});

describe("icon assets", () => {
	it("ships every manifest icon at its declared size, opaque", () => {
		const icons = manifest().icons ?? [];
		expect(icons.map((i) => i.purpose ?? "any")).toEqual([
			"any",
			"any",
			"maskable",
		]);
		for (const icon of icons) {
			const size = Number(icon.sizes?.split("x")[0]);
			expect(pngHeader(`public${icon.src}`)).toEqual(opaqueRgb(size));
		}
	});

	it("ships the favicon, Apple touch icon and iOS AppIcon, opaque", () => {
		expect(pngHeader("app/icon.png")).toEqual(opaqueRgb(32));
		expect(pngHeader("app/apple-icon.png")).toEqual(opaqueRgb(180));
		expect(
			pngHeader(
				"ios/Jester/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png",
			),
		).toEqual(opaqueRgb(1024));
	});
});
