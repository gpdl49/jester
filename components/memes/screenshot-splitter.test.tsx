// @vitest-environment jsdom

import {
	fireEvent,
	render,
	screen,
	waitFor,
	within,
} from "@testing-library/react";
import { beforeEach, expect, it, vi } from "vitest";
import * as splitter from "@/lib/media/edit/split-browser";
import { ScreenshotSplitter } from "./screenshot-splitter";

vi.mock("@/lib/media/edit/split-browser", () => ({
	openScreenshot: vi.fn(),
	drawScreenshotPanel: vi.fn(),
	exportScreenshotPanel: vi.fn(),
	downloadScreenshotPanel: vi.fn(),
}));

const bitmap = { width: 900, height: 2401 } as ImageBitmap;
const close = vi.fn();
const exportBlob = new Blob(["png"], { type: "image/png" });

beforeEach(() => {
	vi.resetAllMocks();
	vi.mocked(splitter.openScreenshot).mockResolvedValue({
		image: bitmap,
		url: "blob:fixture",
		close,
	});
	vi.mocked(splitter.exportScreenshotPanel).mockResolvedValue(exportBlob);
	Object.defineProperty(HTMLElement.prototype, "scrollTo", {
		configurable: true,
		value: vi.fn(),
	});
});

function openSplitter() {
	return render(
		<ScreenshotSplitter
			src="/original"
			alt="Long screenshot"
			onClose={vi.fn()}
		/>,
	);
}

it("moves the default cut, inserts a cut in order, and downloads original rows in numbered parts", async () => {
	const view = openSplitter();
	const defaultRow = await screen.findByRole("slider", { name: "Cut 1 row" });
	expect(defaultRow).toHaveValue("1200");
	fireEvent.change(defaultRow, { target: { value: "1100" } });
	fireEvent.click(screen.getByRole("button", { name: "Move down 1 row" }));
	expect(defaultRow).toHaveValue("1101");
	fireEvent.click(screen.getByRole("button", { name: "Add cut" }));
	expect(screen.getByRole("slider", { name: "Cut 2 row" })).toHaveValue("1751");

	const parts = within(screen.getByRole("list")).getAllByRole("listitem");
	expect(parts).toHaveLength(3);
	expect(
		parts.map((part) =>
			within(part).getByRole("img").getAttribute("aria-label"),
		),
	).toEqual(["Preview of part 1", "Preview of part 2", "Preview of part 3"]);
	for (const [index, part] of parts.entries()) {
		fireEvent.click(
			within(part).getByRole("button", { name: `Download part ${index + 1}` }),
		);
		await waitFor(() =>
			expect(splitter.downloadScreenshotPanel).toHaveBeenNthCalledWith(
				index + 1,
				exportBlob,
				`screenshot-part-0${index + 1}.png`,
			),
		);
	}
	expect(vi.mocked(splitter.exportScreenshotPanel).mock.calls).toEqual([
		[bitmap, { top: 0, height: 1101 }],
		[bitmap, { top: 1101, height: 650 }],
		[bitmap, { top: 1751, height: 650 }],
	]);

	fireEvent.click(screen.getByRole("button", { name: "Remove cut 2" }));
	expect(screen.getByRole("slider", { name: "Cut 1 row" })).toHaveValue("1101");
	fireEvent.click(screen.getByRole("button", { name: "Remove cut 1" }));
	expect(screen.queryByRole("list")).not.toBeInTheDocument();
	view.unmount();
	expect(close).toHaveBeenCalledOnce();
});

it("shows a load error when the original cannot be retrieved", async () => {
	vi.mocked(splitter.openScreenshot).mockRejectedValue(
		new Error("Unavailable"),
	);
	openSplitter();
	expect(await screen.findByRole("alert")).toHaveTextContent(
		"Couldn’t load the original screenshot",
	);
	expect(
		screen.queryByRole("button", { name: "Add cut" }),
	).not.toBeInTheDocument();
});
