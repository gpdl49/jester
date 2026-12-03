import { typedBlob, wholeImage } from "./lib/canvas.js";
import { SignedOutError, saveImage } from "./lib/jester.js";
import { getOrigin } from "./lib/settings.js";

const SAVE = "jester-save";
const SPLIT = "jester-split";

browser.runtime.onInstalled.addListener(async () => {
	await browser.menus.removeAll();
	browser.menus.create({
		id: SAVE,
		title: "Save image to Jester",
		contexts: ["image"],
	});
	browser.menus.create({
		id: SPLIT,
		title: "Split or trim, then save to Jester…",
		contexts: ["image"],
	});
});

/** Images waiting for the split page that was opened for them. */
const pending = new Map();
/** Notification ID -> page to open when it is clicked. */
const notificationLinks = new Map();

/**
 * Reads a blob: URL inside the page that owns it. Runs in the page.
 * @param {string} url
 * @returns {Promise<string>} a data: URL
 */
async function readBlobUrl(url) {
	const blob = await (await fetch(url)).blob();
	return new Promise((resolve, reject) => {
		const reader = new FileReader();
		reader.onload = () => resolve(String(reader.result));
		reader.onerror = () => reject(reader.error);
		reader.readAsDataURL(blob);
	});
}

/**
 * Downloads the clicked image. The extension's host permission lets it read
 * cross-origin images; blob: URLs only exist inside their page.
 * @param {browser.menus.OnClickData} info
 * @param {browser.tabs.Tab | undefined} tab
 */
async function fetchImage(info, tab) {
	let src = info.srcUrl ?? "";
	if (src.startsWith("blob:")) {
		if (tab?.id === undefined) throw new Error("Couldn’t read this image.");
		const [result] = await browser.scripting.executeScript({
			target: { tabId: tab.id, frameIds: [info.frameId ?? 0] },
			func: readBlobUrl,
			args: [src],
		});
		src = String(result?.result ?? "");
	}
	const response = await fetch(src, { credentials: "include" });
	if (!response.ok) {
		throw new Error(`Couldn’t download the image (HTTP ${response.status}).`);
	}
	return typedBlob(
		await response.arrayBuffer(),
		response.headers.get("content-type") ?? "",
	);
}

/**
 * @param {string} id
 * @param {string} title
 * @param {string} message
 * @param {string} [link]
 */
async function notify(id, title, message, link) {
	if (link) notificationLinks.set(id, link);
	else notificationLinks.delete(id);
	await browser.notifications.create(id, {
		type: "basic",
		iconUrl: browser.runtime.getURL("icons/icon-96.png"),
		title,
		message,
	});
}

browser.notifications.onClicked.addListener(async (id) => {
	const url = notificationLinks.get(id);
	if (!url) return;
	notificationLinks.delete(id);
	await browser.tabs.create({ url });
	await browser.notifications.clear(id);
});

/**
 * @param {browser.menus.OnClickData} info
 * @param {browser.tabs.Tab | undefined} tab
 */
async function quickSave(info, tab) {
	const id = `jester-${crypto.randomUUID()}`;
	const origin = await getOrigin();
	await notify(id, "Saving to Jester…", describeSource(info.srcUrl));
	try {
		const blob = await wholeImage(await fetchImage(info, tab));
		await saveImage({ origin }, blob);
		await notify(
			id,
			"Saved to Jester",
			"It appears in the library once Jester has imported it.",
			`${origin}/memes`,
		);
	} catch (error) {
		if (error instanceof SignedOutError) {
			await notify(id, "Sign in to Jester", error.message, origin);
		} else {
			await notify(id, "Couldn’t save the image", errorMessage(error));
		}
	}
}

/**
 * @param {browser.menus.OnClickData} info
 * @param {browser.tabs.Tab | undefined} tab
 */
async function openSplitter(info, tab) {
	const id = crypto.randomUUID();
	try {
		pending.set(id, {
			blob: await fetchImage(info, tab),
			src: info.srcUrl ?? "",
			page: info.pageUrl ?? tab?.url ?? "",
		});
	} catch (error) {
		await notify(
			`jester-${id}`,
			"Couldn’t open the image",
			errorMessage(error),
		);
		return;
	}
	await browser.tabs.create({
		url: browser.runtime.getURL(`split.html?id=${id}`),
		index: tab ? tab.index + 1 : undefined,
		openerTabId: tab?.id,
	});
}

/**
 * A short label for an image address; data: URLs can be megabytes long.
 * @param {string | undefined} src
 */
function describeSource(src) {
	try {
		const url = new URL(src ?? "");
		if (url.protocol === "http:" || url.protocol === "https:") {
			return `Image from ${url.hostname}`;
		}
	} catch {}
	return "Image from this page";
}

/** @param {unknown} error */
function errorMessage(error) {
	return error instanceof Error ? error.message : String(error);
}

browser.menus.onClicked.addListener((info, tab) => {
	if (info.menuItemId === SAVE) return quickSave(info, tab);
	if (info.menuItemId === SPLIT) return openSplitter(info, tab);
});

browser.runtime.onMessage.addListener(async (message) => {
	if (message?.type !== "jester:take-image") return undefined;
	const item = pending.get(message.id);
	pending.delete(message.id);
	if (!item) return null;
	return {
		bytes: await item.blob.arrayBuffer(),
		type: item.blob.type,
		src: item.src,
		page: item.page,
	};
});
