// @vitest-environment jsdom
import "@testing-library/jest-dom/vitest";
import { readFileSync } from "node:fs";
import path from "node:path";
import { cleanup, render } from "@testing-library/react";
import { afterEach, describe, expect, it } from "vitest";
import { BRAND_COLORS, BrandMark, CAP_PATH } from "@/components/brand-mark";

afterEach(cleanup);

const iconSvg = readFileSync(
	path.resolve(import.meta.dirname, "../branding/icon.svg"),
	"utf8",
);

describe("BrandMark", () => {
	it("is decorative so the Jester wordmark stays the accessible name", () => {
		const { container } = render(<BrandMark className="size-7" />);
		const svg = container.querySelector("svg");
		expect(svg).toHaveAttribute("aria-hidden", "true");
		expect(svg).toHaveClass("size-7");
	});

	it("draws the same cap and colors as the icon source", () => {
		expect(iconSvg).toContain(`d="${CAP_PATH}"`);
		expect(iconSvg).toContain('transform="translate(0 22)"');
		for (const color of Object.values(BRAND_COLORS)) {
			expect(iconSvg).toContain(`fill="${color}"`);
		}
		const { container } = render(<BrandMark />);
		const paths = container.querySelectorAll("path");
		expect([...paths].map((p) => p.getAttribute("d"))).toEqual([
			CAP_PATH,
			CAP_PATH,
		]);
		expect(container.querySelectorAll("circle")).toHaveLength(3);
	});
});
