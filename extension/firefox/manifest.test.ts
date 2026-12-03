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
