import sharp from "sharp";
import { expect, it } from "vitest";
import { cropImage } from "./crop";

it("extracts the top half after applying portrait EXIF orientation", async () => {
	const source = await sharp(
		Buffer.from([
			255, 0, 0, 0, 0, 255, 255, 0, 0, 0, 0, 255, 255, 0, 0, 0, 0, 255,
		]),
		{ raw: { width: 2, height: 3, channels: 3 } },
	)
		.withMetadata({ orientation: 6 })
		.png()
		.toBuffer();
	const cropped = await cropImage(source, {
		x: 0,
		y: 0,
		width: 1,
		height: 0.5,
	});
	const { data, info } = await sharp(cropped)
		.raw()
		.toBuffer({ resolveWithObject: true });
	expect([info.width, info.height, info.channels]).toEqual([3, 1, 3]);
	expect([...data]).toEqual([255, 0, 0, 255, 0, 0, 255, 0, 0]);
});
