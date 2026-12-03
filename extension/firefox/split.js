import { decode, encode, sample, typedBlob, wholeImage } from "./lib/canvas.js";
import { isAnimated } from "./lib/image.js";
import { SignedOutError, saveImage, waitForPanelImport } from "./lib/jester.js";
import { getOrigin } from "./lib/settings.js";
import {
	addCut,
	moveCut,
	panelsFromCuts,
	suggestCuts,
	trimPanel,
} from "./lib/split.js";

const $ = (/** @type {string} */ id) => {
	const element = document.getElementById(id);
	if (!element) throw new Error(`Missing #${id}`);
	return element;
};
const frame = $("frame");
const overlay = $("overlay");
const imageElement = /** @type {HTMLImageElement} */ ($("image"));
const trimInput = /** @type {HTMLInputElement} */ ($("trim"));
const saveButton = /** @type {HTMLButtonElement} */ ($("save"));
const detectButton = /** @type {HTMLButtonElement} */ ($("detect"));
const clearButton = /** @type {HTMLButtonElement} */ ($("clear"));
const panelList = $("panels");
const status = $("status");

/**
 * @typedef {import("./lib/split.js").Rect} Rect
 * @typedef {{rect: Rect, include: boolean, state: string, error: boolean}} Panel
 */

const state = {
	/** @type {Blob | null} */ blob: null,
	/** @type {ImageBitmap | null} */ image: null,
	/** @type {ImageData | null} */ pixels: null,
	scale: 1,
	animated: false,
	/** @type {number[]} sorted fractions of the height */ cuts: [],
	/** @type {Panel[]} */ panels: [],
	/** @type {{ id: string, panels: Panel[] } | null} */ group: null,
	saving: false,
	saved: false,
};

/** @param {string} message @param {boolean} [error] */
function setStatus(message, error = false) {
	status.textContent = message;
	status.classList.toggle("error", error);
}

function computePanels() {
	const { image, pixels } = state;
	if (!image || !pixels) return;
	const previous = state.panels;
	state.panels = panelsFromCuts(state.cuts, image.width, image.height).map(
		(panel, index) => ({
			rect: trimInput.checked
				? trimPanel(pixels, panel, state.scale, image.width, image.height)
				: panel,
			include: previous[index]?.include ?? true,
			state: "",
			error: false,
		}),
	);
	render();
}

function render() {
	const { image } = state;
	if (!image) return;
	const locked = state.animated || state.saving || state.saved || !!state.group;
	frame.classList.toggle("locked", locked);
	detectButton.disabled = locked;
	clearButton.disabled = locked || state.cuts.length === 0;
	trimInput.disabled = locked;

	overlay.replaceChildren();
	const edges = [0, ...state.cuts, 1];
	state.panels.forEach((panel, index) => {
		const box = document.createElement("div");
		box.className = "panel";
		const top = edges[index] ?? 0;
		const bottom = edges[index + 1] ?? 1;
		box.style.top = `${top * 100}%`;
		box.style.height = `${(bottom - top) * 100}%`;
		const kept = document.createElement("div");
		kept.className = "kept";
		const panelTop = top * image.height;
		const panelHeight = (bottom - top) * image.height;
		kept.style.left = `${(panel.rect.x / image.width) * 100}%`;
		kept.style.width = `${(panel.rect.width / image.width) * 100}%`;
		kept.style.top = `${((panel.rect.y - panelTop) / panelHeight) * 100}%`;
		kept.style.height = `${(panel.rect.height / panelHeight) * 100}%`;
		if (!panel.include) kept.style.boxShadow = "0 0 0 100vmax #000a";
		box.append(kept);
		overlay.append(box);
	});
	if (!locked) {
		state.cuts.forEach((cut, index) => {
			const line = document.createElement("div");
			line.className = "cut";
			line.style.top = `${cut * 100}%`;
			line.dataset.index = String(index);
			const remove = document.createElement("button");
			remove.type = "button";
			remove.textContent = "×";
			remove.title = "Remove this cut";
			remove.addEventListener("click", (event) => {
				event.stopPropagation();
				state.cuts = state.cuts.filter((_, i) => i !== index);
				computePanels();
			});
			line.append(remove);
			line.addEventListener("pointerdown", startDrag);
			overlay.append(line);
		});
	}
	renderPanelList();
}

function renderPanelList() {
	const { image } = state;
	if (!image) return;
	const included = state.panels.filter((panel) => panel.include).length;
	$("count").textContent =
		state.panels.length === 1
			? "1 image"
			: `${state.panels.length} images (${included} selected)`;
	saveButton.textContent = state.saved
		? "Saved"
		: state.group
			? "Retry saving set"
			: included === 1
				? "Save 1 image"
				: `Save as hard set (${included} panels)`;
	saveButton.disabled =
		included > 20 || included === 0 || state.saving || state.saved;

	panelList.replaceChildren(
		...state.panels.map((panel, index) => {
			const item = document.createElement("li");
			const toggle = document.createElement("input");
			toggle.type = "checkbox";
			toggle.checked = panel.include;
			toggle.disabled =
				state.saving ||
				state.saved ||
				!!state.group ||
				state.panels.length === 1;
			toggle.ariaLabel = `Include image ${index + 1}`;
			toggle.addEventListener("change", () => {
				panel.include = toggle.checked;
				render();
			});
			const thumb = document.createElement("canvas");
			const size = 144;
			const ratio = Math.min(size / panel.rect.width, size / panel.rect.height);
			thumb.width = Math.max(1, Math.round(panel.rect.width * ratio));
			thumb.height = Math.max(1, Math.round(panel.rect.height * ratio));
			thumb
				.getContext("2d")
				?.drawImage(
					image,
					panel.rect.x,
					panel.rect.y,
					panel.rect.width,
					panel.rect.height,
					0,
					0,
					thumb.width,
					thumb.height,
				);
			const label = document.createElement("div");
			const title = document.createElement("div");
			title.textContent = `${index + 1}. ${panel.rect.width} × ${panel.rect.height}`;
			const note = document.createElement("div");
			note.className = `state${panel.error ? " error" : panel.state === "Saved" ? " ok" : ""}`;
			note.textContent = panel.state;
			label.append(title, note);
			item.append(toggle, thumb, label);
			return item;
		}),
	);
}

/** Fraction of the image height under the pointer. */
function pointerFraction(/** @type {PointerEvent | MouseEvent} */ event) {
	const bounds = imageElement.getBoundingClientRect();
	return Math.min(1, Math.max(0, (event.clientY - bounds.top) / bounds.height));
}

/** @param {PointerEvent} event */
function startDrag(event) {
	const line = /** @type {HTMLElement} */ (event.currentTarget);
	if (event.target instanceof HTMLButtonElement || !state.image) return;
	event.preventDefault();
	event.stopPropagation();
	line.setPointerCapture(event.pointerId);
	const index = Number(line.dataset.index);
	const height = state.image.height;
	const move = (/** @type {PointerEvent} */ next) => {
		state.cuts = moveCut(state.cuts, index, pointerFraction(next), height);
		line.style.top = `${(state.cuts[index] ?? 0) * 100}%`;
	};
	const end = () => {
		line.removeEventListener("pointermove", move);
		line.removeEventListener("pointerup", end);
		line.removeEventListener("pointercancel", end);
		computePanels();
	};
	line.addEventListener("pointermove", move);
	line.addEventListener("pointerup", end);
	line.addEventListener("pointercancel", end);
}

frame.addEventListener("click", (event) => {
	if (
		!state.image ||
		state.animated ||
		state.saving ||
		state.saved ||
		state.group
	)
		return;
	// Panels ignore pointer events, so clicks on the image land on the overlay.
	if (event.target !== overlay) return;
	state.cuts = addCut(state.cuts, pointerFraction(event), state.image.height);
	computePanels();
});

detectButton.addEventListener("click", () => detect(true));
clearButton.addEventListener("click", () => {
	state.cuts = [];
	computePanels();
});
trimInput.addEventListener("change", computePanels);

/** @param {boolean} announce */
function detect(announce) {
	if (!state.pixels) return;
	state.cuts = suggestCuts(state.pixels);
	computePanels();
	if (state.cuts.length > 0) {
		setStatus(
			`Found ${state.cuts.length + 1} images separated by blank gaps. Check the cuts before saving.`,
		);
	} else if (announce) {
		setStatus("No blank gaps found. Click the image to add cuts yourself.");
	}
}

saveButton.addEventListener("click", async () => {
	const { image, blob } = state;
	if (!image || !blob || state.saving) return;
	state.saving = true;
	setStatus("Saving…");
	render();
	const origin = await getOrigin();
	const selected = state.panels.filter((panel) => panel.include);
	if (!state.group && selected.length > 1) {
		state.group = { id: crypto.randomUUID(), panels: selected };
	}
	render();
	let saved = 0;
	let failed = 0;
	/** @type {{panel: Panel, uploadId: string}[]} */
	const pending = [];
	const whole = (/** @type {Rect} */ rect) =>
		rect.x === 0 &&
		rect.y === 0 &&
		rect.width === image.width &&
		rect.height === image.height;
	for (const [position, panel] of (state.group?.panels ?? selected).entries()) {
		if (!panel.include) continue;
		panel.state = "Saving…";
		panel.error = false;
		renderPanelList();
		try {
			const upload =
				state.animated || whole(panel.rect)
					? await wholeImage(blob)
					: await encode(image, panel.rect, blob.type);
			const response = await saveImage(
				{ origin },
				upload,
				state.group
					? {
							id: state.group.id,
							count: state.group.panels.length,
							position,
						}
					: undefined,
			);
			if (state.group && response.status !== "imported") {
				pending.push({ panel, uploadId: response.id });
				panel.state = "Importing…";
			} else {
				panel.state = "Saved";
				panel.include = false;
				saved++;
			}
		} catch (error) {
			panel.error = true;
			if (error instanceof SignedOutError) {
				panel.state = "Not saved";
				state.saving = false;
				status.replaceChildren(
					`${error.message} `,
					link(origin, "Open Jester"),
				);
				status.classList.add("error");
				render();
				return;
			}
			panel.state = error instanceof Error ? error.message : String(error);
			failed++;
		}
		renderPanelList();
	}
	await Promise.all(
		pending.map(async ({ panel, uploadId }) => {
			try {
				await waitForPanelImport({ origin }, uploadId);
				panel.state = "Saved";
				panel.include = false;
				saved++;
			} catch (error) {
				panel.error = true;
				panel.state = error instanceof Error ? error.message : String(error);
				failed++;
			}
		}),
	);

	state.saving = false;
	state.saved = failed === 0;
	render();
	status.replaceChildren(
		failed
			? `Saved ${saved}, ${failed} failed. Select the failed images and try again. `
			: state.group
				? "Uploaded the set. It appears in the library after all panels import. "
				: `Saved ${saved} ${saved === 1 ? "image" : "images"}. They appear in the library once Jester has imported them. `,
		link(`${origin}/memes`, "Open library"),
	);
	status.classList.toggle("error", failed > 0);
});

/** @param {string} href @param {string} text */
function link(href, text) {
	const anchor = document.createElement("a");
	anchor.href = href;
	anchor.target = "_blank";
	anchor.textContent = text;
	return anchor;
}

/**
 * Opens an image by address (split.html?src=…), for images that don't need
 * the page's context to download.
 * @param {string} src
 */
async function fetchSource(src) {
	try {
		const response = await fetch(src, { credentials: "include" });
		if (!response.ok) return null;
		return {
			bytes: await response.arrayBuffer(),
			type: response.headers.get("content-type") ?? "",
			src,
			page: src,
		};
	} catch {
		return null;
	}
}

async function load() {
	const params = new URLSearchParams(location.search);
	const id = params.get("id");
	const src = params.get("src");
	const item = id
		? await browser.runtime.sendMessage({ type: "jester:take-image", id })
		: src
			? await fetchSource(src)
			: null;
	if (!item) {
		$("count").textContent = "Image unavailable";
		setStatus(
			"This image is no longer available. Right-click it and choose Split again.",
			true,
		);
		return;
	}
	const source = /** @type {HTMLAnchorElement} */ ($("source"));
	source.href = item.page || item.src;
	source.textContent = item.page || item.src;
	try {
		state.blob = typedBlob(item.bytes, item.type);
		state.animated = isAnimated(new Uint8Array(item.bytes));
		state.image = await decode(state.blob);
		const { pixels, scale } = sample(state.image);
		state.pixels = pixels;
		state.scale = scale;
	} catch {
		$("count").textContent = "Unsupported image";
		setStatus("Firefox couldn’t decode this image.", true);
		return;
	}
	const url = URL.createObjectURL(state.blob);
	imageElement.src = url;
	await imageElement.decode().catch(() => undefined);
	if (state.animated) {
		trimInput.checked = false;
		$("hint").textContent =
			"Animated images are saved whole, without cuts or trimming.";
		computePanels();
		return;
	}
	detect(false);
}

load();
