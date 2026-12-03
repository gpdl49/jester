import { existsSync, readFileSync } from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";

const root = import.meta.dirname;
const manifest = JSON.parse(
	readFileSync(path.join(root, "manifest.json"), "utf8"),
);

describe("Firefox manifest", () => {
	it("references files that exist", () => {
		const files = [
			...Object.values(manifest.icons as Record<string, string>),
			...manifest.background.scripts,
			manifest.options_ui.page,
			"split.html",
		];
		for (const file of files) {
			expect(existsSync(path.join(root, file)), file).toBe(true);
		}
	});

	it("runs the background as a module with the permissions it uses", () => {
		expect(manifest.manifest_version).toBe(3);
		expect(manifest.background.type).toBe("module");
		expect(manifest.permissions).toEqual(
			expect.arrayContaining([
				"menus",
				"notifications",
				"scripting",
				"storage",
			]),
		);
		expect(manifest.browser_specific_settings.gecko.id).toMatch(/@/);
	});

	it("targets desktop Firefox 140+, which shows the built-in data consent", () => {
		const gecko = manifest.browser_specific_settings.gecko;
		expect(gecko.strict_min_version).toBe("140.0");
		expect(manifest.browser_specific_settings.gecko_android).toBeUndefined();
		// The image bytes are page content sent to Jester; nothing else is
		// collected (no page or image URLs, no browsing history).
		expect(gecko.data_collection_permissions).toEqual({
			required: ["websiteContent"],
		});
	});

	it("uses the Jester icons rendered from branding/icon.svg", () => {
		for (const [size, file] of Object.entries(
			manifest.icons as Record<string, string>,
		)) {
			const data = readFileSync(path.join(root, file));
			expect(data.subarray(12, 16).toString("latin1"), file).toBe("IHDR");
			expect(data.readUInt32BE(16), file).toBe(Number(size));
			expect(data.readUInt32BE(20), file).toBe(Number(size));
		}
		const render = readFileSync(
			path.join(root, "../../branding/render-icons.py"),
			"utf8",
		);
		for (const file of Object.values(
			manifest.icons as Record<string, string>,
		)) {
			expect(render).toContain(`"extension/firefox/${file}"`);
		}
	});

	it("keeps tests and docs out of the web-ext package", async () => {
		const { default: config } = await import("./web-ext-config.mjs");
		expect(config.ignoreFiles).toEqual(
			expect.arrayContaining([
				"**/*.test.ts",
				"README.md",
				"web-ext-config.mjs",
			]),
		);
	});

	it("loads only local scripts from its pages", () => {
		for (const page of ["split.html", "options.html"]) {
			const html = readFileSync(path.join(root, page), "utf8");
			const sources = [...html.matchAll(/<script[^>]*src="([^"]+)"/g)].map(
				(match) => match[1] ?? "",
			);
			expect(sources.length, page).toBeGreaterThan(0);
			for (const src of sources) {
				expect(src).not.toMatch(/^[a-z]+:/i);
				expect(existsSync(path.join(root, src)), src).toBe(true);
			}
		}
	});
});
