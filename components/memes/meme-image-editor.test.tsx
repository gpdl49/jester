// @vitest-environment jsdom

import { fireEvent, render, screen, within } from "@testing-library/react";
import { afterEach, expect, it, vi } from "vitest";
import { MemeImageEditor } from "./meme-image-editor";

afterEach(() => vi.restoreAllMocks());

it("crops, composites edited captions at their positions, and resets the preview", async () => {
	const ctx = {
		drawImage: vi.fn(),
		measureText: vi.fn(() => ({ width: 80 })),
		strokeText: vi.fn(),
		fillText: vi.fn(),
	};
	vi.spyOn(HTMLCanvasElement.prototype, "getContext").mockReturnValue(
		ctx as unknown as CanvasRenderingContext2D,
	);
	const { container } = render(
		<MemeImageEditor
			src="/meme.webp"
			alt="Test meme"
			width={400}
			height={200}
			onClose={vi.fn()}
		/>,
	);
	// The source image is hidden until its load completes.
	const image = container.querySelector("img");
	if (!image) throw new Error("Missing source image");
	Object.defineProperties(image, {
		naturalWidth: { value: 400 },
		naturalHeight: { value: 200 },
	});
	fireEvent.load(image);

	fireEvent.change(await screen.findByRole("slider", { name: "Left edge" }), {
		target: { value: "250" },
	});
	fireEvent.click(screen.getByRole("button", { name: "Add image caption" }));
	const caption = screen.getByRole("group", { name: "Caption 1" });
	const text = within(caption).getByRole("textbox", { name: "Text" });
	fireEvent.change(text, { target: { value: "Before" } });
	const initial = ctx.fillText.mock.lastCall;
	fireEvent.change(
		within(caption).getByRole("slider", { name: "Horizontal position" }),
		{ target: { value: "100" } },
	);
	fireEvent.change(
		within(caption).getByRole("slider", { name: "Vertical position" }),
		{ target: { value: "0" } },
	);
	fireEvent.change(text, { target: { value: "After\nTwo lines" } });

	expect(
		screen.getByRole("img", { name: "Test meme. After Two lines" }),
	).toBeVisible();
	expect(ctx.drawImage).toHaveBeenLastCalledWith(
		image,
		100,
		0,
		300,
		200,
		0,
		0,
		300,
		200,
	);
	expect(ctx.strokeText).toHaveBeenCalledWith(
		"After",
		expect.any(Number),
		expect.any(Number),
		expect.any(Number),
	);
	const [label, x, y] = ctx.fillText.mock.lastCall ?? [];
	expect(label).toBe("Two lines");
	expect(x).toBeGreaterThan(initial?.[1]);
	expect(y).toBeLessThan(initial?.[2]);

	fireEvent.click(
		within(caption).getByRole("button", { name: "Remove caption" }),
	);
	expect(
		screen.queryByRole("group", { name: "Caption 1" }),
	).not.toBeInTheDocument();
	fireEvent.click(screen.getByRole("button", { name: "Reset edits" }));
	expect(screen.getByRole("slider", { name: "Left edge" })).toHaveValue("0");
	expect(screen.getByRole("button", { name: "Crop view" })).toHaveAttribute(
		"aria-pressed",
		"true",
	);
	expect(ctx.drawImage).toHaveBeenLastCalledWith(
		image,
		0,
		0,
		400,
		200,
		0,
		0,
		400,
		200,
	);
});

it("shows a load error and lets the user close the editor", () => {
	const onClose = vi.fn();
	const { container } = render(
		<MemeImageEditor
			src="/meme.webp"
			alt="Test meme"
			width={400}
			height={200}
			onClose={onClose}
		/>,
	);
	const image = container.querySelector("img");
	if (!image) throw new Error("Missing source image");
	fireEvent.error(image);
	expect(screen.getByRole("alert")).toHaveTextContent(
		"Couldn’t load this image",
	);
	fireEvent.click(screen.getByRole("button", { name: "Close editor" }));
	expect(onClose).toHaveBeenCalledOnce();
});
