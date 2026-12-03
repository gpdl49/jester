import { DEFAULT_ORIGIN, normalizeOrigin } from "./jester.js";

/** The configured Jester origin. */
export async function getOrigin() {
	const { origin } = await browser.storage.sync.get({ origin: DEFAULT_ORIGIN });
	try {
		return normalizeOrigin(String(origin));
	} catch {
		return DEFAULT_ORIGIN;
	}
}

/** @param {string} input */
export async function setOrigin(input) {
	const origin = normalizeOrigin(input);
	await browser.storage.sync.set({ origin });
	return origin;
}
