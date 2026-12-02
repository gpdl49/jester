import { test } from "vitest";
import { loadAutoCropFixtures } from "./fixtures";
import { suggestAutoCrop } from "./index";
import { createLayoutAutoCropInference } from "./layout";

const fixtures = await loadAutoCropFixtures();
const options = { minimumConfidence: 0.8 };

test("layout only", async ({ bench }) => {
	const infer = createLayoutAutoCropInference();
	await bench("seven screenshots", async () => {
		for (const { image } of fixtures) {
			await suggestAutoCrop(image, infer, options);
		}
	}).run();
});

test("layout with injected OCR", async ({ bench }) => {
	const inputs = fixtures.map(({ image, textRegions }) => ({
		image,
		infer: createLayoutAutoCropInference(async () => textRegions),
	}));
	await bench("seven screenshots", async () => {
		for (const { image, infer } of inputs) {
			await suggestAutoCrop(image, infer, options);
		}
	}).run();
});
