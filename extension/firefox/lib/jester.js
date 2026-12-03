import { isUploadable, MAX_UPLOAD_BYTES, UPLOAD_TYPES } from "./image.js";

export const DEFAULT_ORIGIN = "https://jester.vidur.xyz";

/** The browser has no Jester session (oauth2-proxy redirected or said 401). */
export class SignedOutError extends Error {
	constructor() {
		super("Sign in to Jester in this browser, then try again.");
		this.name = "SignedOutError";
	}
}

/** Jester answered with its `{error, message}` shape or something unexpected. */
export class JesterError extends Error {
	/**
	 * @param {string} message
	 * @param {number} status
	 * @param {string | null} [code]
	 */
	constructor(message, status, code = null) {
		super(message);
		this.name = "JesterError";
		this.status = status;
		this.code = code;
	}
}

/**
 * Parses the configured Jester address into an origin. HTTPS only, except a
 * local development server.
 * @param {string} input
 */
export function normalizeOrigin(input) {
	let url;
	try {
		url = new URL(input.trim());
	} catch {
		throw new Error("Enter a full address, such as https://jester.example.com");
	}
	const local = ["localhost", "127.0.0.1", "[::1]"].includes(url.hostname);
	if (url.protocol !== "https:" && !(local && url.protocol === "http:")) {
		throw new Error("Jester must use HTTPS.");
	}
	return url.origin;
}

/**
 * @typedef {{
 *   origin: string,
 *   fetch?: typeof fetch,
 * }} JesterOptions
 * @typedef {{id: string, status: string, memeId: string | null, error?: string | null}} Upload
 */

/**
 * A same-origin JSON request with the browser's Jester session cookie.
 * Redirects are not followed: oauth2-proxy answers a missing session with
 * a redirect to the sign-in page.
 * @param {JesterOptions} options
 * @param {string} path
 * @param {unknown} [body]
 */
async function call({ origin, fetch: send = fetch }, path, body) {
	const response = await send(`${origin}/api${path}`, {
		method: body === undefined ? "GET" : "POST",
		credentials: "include",
		redirect: "manual",
		cache: "no-store",
		headers: {
			Accept: "application/json",
			...(body === undefined ? {} : { "Content-Type": "application/json" }),
		},
		body: body === undefined ? undefined : JSON.stringify(body),
	});
	if (
		response.type === "opaqueredirect" ||
		response.status === 401 ||
		(response.status >= 300 && response.status < 400)
	) {
		throw new SignedOutError();
	}
	const json = (response.headers.get("content-type") ?? "").includes(
		"application/json",
	);
	// A sign-in page served with 200 also means there is no session.
	if (!json) {
		if (response.ok) throw new SignedOutError();
		throw new JesterError(
			`Jester returned HTTP ${response.status}.`,
			response.status,
		);
	}
	const data = await response.json();
	if (!response.ok) {
		throw new JesterError(
			typeof data?.message === "string"
				? data.message
				: `Jester returned HTTP ${response.status}.`,
			response.status,
			typeof data?.error === "string" ? data.error : null,
		);
	}
	return data;
}

/**
 * The signed-in user, to check the connection from the options page.
 * @param {JesterOptions} options
 * @returns {Promise<{username: string | null, email: string | null}>}
 */
export function whoAmI(options) {
	return call(options, "/me");
}

/**
 * Only the S3 URL Jester presigned may receive the bytes: HTTPS, or HTTP
 * when Jester itself runs locally (MinIO in development).
 * @param {string} uploadUrl
 * @param {string} origin
 */
function checkUploadUrl(uploadUrl, origin) {
	const url = new URL(uploadUrl);
	const devOrigin = new URL(origin).protocol === "http:";
	if (url.protocol !== "https:" && !(devOrigin && url.protocol === "http:")) {
		throw new JesterError("Jester returned an insecure upload address.", 0);
	}
}

/**
 * Saves one image: reserve an upload, PUT the bytes to the presigned S3 URL
 * (without cookies), then mark it complete so Jester imports it.
 * @param {JesterOptions} options
 * @param {Blob} blob must already be an accepted type within the size limit
 * @param {{id: string, count: number, position: number}} [hardSet]
 * @returns {Promise<Upload>}
 */
export async function saveImage(options, blob, hardSet) {
	if (!UPLOAD_TYPES.includes(blob.type)) {
		throw new JesterError(`Jester can't store ${blob.type || "this file"}.`, 0);
	}
	if (!isUploadable(blob.type, blob.size)) {
		throw new JesterError(
			`Images must be under ${MAX_UPLOAD_BYTES / 1024 / 1024} MiB.`,
			0,
			"too_large",
		);
	}
	/** @type {{upload: Upload, uploadUrl: string, uploadHeaders: Record<string, string>, hardSet?: { id: string, count: number, position: number }}} */
	const created = await call(options, "/uploads", {
		contentType: blob.type,
		size: blob.size,
		...(hardSet ? { hardSet } : {}),
	});
	if (
		hardSet &&
		(created.hardSet?.id !== hardSet.id ||
			created.hardSet?.count !== hardSet.count ||
			created.hardSet?.position !== hardSet.position)
	) {
		throw new JesterError(
			"This Jester server does not support grouped uploads yet.",
			409,
		);
	}
	if (hardSet && created.upload.status === "imported") return created.upload;
	if (hardSet && created.upload.status === "complete") {
		return call(
			options,
			`/uploads/${encodeURIComponent(created.upload.id)}/complete`,
			{},
		);
	}
	checkUploadUrl(created.uploadUrl, options.origin);
	const send = options.fetch ?? fetch;
	const put = await send(created.uploadUrl, {
		method: "PUT",
		headers: created.uploadHeaders,
		body: blob,
		credentials: "omit",
		redirect: "error",
	});
	if (!put.ok) {
		throw new JesterError(
			`Storage rejected the upload (HTTP ${put.status}).`,
			put.status,
		);
	}
	return call(
		options,
		`/uploads/${encodeURIComponent(created.upload.id)}/complete`,
		{},
	);
}

/** @param {JesterOptions} options @param {string} uploadId */
export async function waitForPanelImport(options, uploadId) {
	for (let attempt = 0; ; attempt++) {
		/** @type {Upload} */
		const upload = await call(
			options,
			`/uploads/${encodeURIComponent(uploadId)}`,
		);
		if (upload.status === "failed")
			throw new JesterError(upload.error ?? "Panel import failed.", 422);
		if (upload.status === "imported" || attempt === 20) return upload;
		await new Promise((resolve) => setTimeout(resolve, 1500));
	}
}
