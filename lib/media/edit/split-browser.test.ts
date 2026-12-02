// @vitest-environment jsdom

import { afterEach, expect, it, vi } from "vitest";
import { exportScreenshotPanel, openScreenshot } from "./split-browser";

afterEach(() => vi.restoreAllMocks());

it("encodes a PNG at the source width and exact span of the requested rows", async () => {
	const drawImage = vi.fn();
	vi.spyOn(HTMLCanvasElement.prototype, "getContext").mockReturnValue({
		drawImage,
	} as unknown as CanvasRenderingContext2D);
	const png = new Blob(["png"], { type: "image/png" });
	const encode = vi
		.spyOn(HTMLCanvasElement.prototype, "toBlob")
		.mockImplementation(function (this: HTMLCanvasElement, callback, type) {
			expect([this.width, this.height, type]).toEqual([901, 1901, "image/png"]);
			callback(png);
		});
	const bitmap = { width: 901, height: 2902 } as ImageBitmap;
	await expect(
		exportScreenshotPanel(bitmap, { top: 1001, height: 1901 }),
	).resolves.toBe(png);
	expect(drawImage).toHaveBeenCalledWith(
		bitmap,
		0,
		1001,
		901,
		1901,
		0,
		0,
		901,
		1901,
	);
	expect(encode).toHaveBeenCalledOnce();
});

it("rejects an animated WebP before decoding", async () => {
	const animated = new Uint8Array(21);
	animated.set(new TextEncoder().encode("RIFF\0\0\0\0WEBPVP8X"));
	animated[20] = 2;
	vi.stubGlobal("fetch", vi.fn().mockResolvedValue(new Response(animated)));
	const createImageBitmap = vi.fn();
	vi.stubGlobal("createImageBitmap", createImageBitmap);
	await expect(
		openScreenshot("/original", new AbortController().signal),
	).rejects.toThrow("still PNG");
	expect(createImageBitmap).not.toHaveBeenCalled();
});
