import { SignedOutError, whoAmI } from "./lib/jester.js";
import { getOrigin, setOrigin } from "./lib/settings.js";

const form = /** @type {HTMLFormElement} */ (document.getElementById("form"));
const input = /** @type {HTMLInputElement} */ (
	document.getElementById("origin")
);
const status = /** @type {HTMLElement} */ (document.getElementById("status"));
const check = /** @type {HTMLButtonElement} */ (
	document.getElementById("check")
);

/** @param {string} message @param {boolean} [error] */
function show(message, error = false) {
	status.textContent = message;
	status.classList.toggle("error", error);
}

form.addEventListener("submit", async (event) => {
	event.preventDefault();
	try {
		input.value = await setOrigin(input.value);
		show("Saved.");
	} catch (error) {
		show(error instanceof Error ? error.message : String(error), true);
	}
});

check.addEventListener("click", async () => {
	show("Checking…");
	try {
		const origin = await setOrigin(input.value);
		input.value = origin;
		const me = await whoAmI({ origin });
		show(`Connected as ${me.username ?? me.email ?? "your Jester account"}.`);
	} catch (error) {
		show(
			error instanceof SignedOutError
				? error.message
				: error instanceof Error
					? error.message
					: String(error),
			true,
		);
	}
});

getOrigin().then((origin) => {
	input.value = origin;
});
