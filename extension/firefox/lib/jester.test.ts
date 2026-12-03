import { describe, expect, it } from "vitest";
import {
	JesterError,
	normalizeOrigin,
	SignedOutError,
	saveImage,
	whoAmI,
} from "./jester.js";

const origin = "https://jester.example.com";
const uploadUrl =
	"https://bucket.s3.example.com/uploads/u1?X-Amz-Signature=abc";

type Call = { url: string; init: RequestInit };

function json(status: number, body: unknown) {
	return new Response(JSON.stringify(body), {
		status,
		headers: { "Content-Type": "application/json" },
	});
}

/** A fake fetch that answers in order and records each request. */
function fakeFetch(...responses: (Response | (() => Response))[]) {
	const calls: Call[] = [];
	const send = async (input: RequestInfo | URL, init: RequestInit = {}) => {
		calls.push({ url: String(input), init });
		const next = responses.shift();
		if (!next) throw new Error(`Unexpected request to ${input}`);
		return typeof next === "function" ? next() : next;
	};
	return { calls, fetch: send as typeof fetch };
}

const created = {
	upload: { id: "u1", status: "pending", memeId: null },
	uploadUrl,
	uploadHeaders: { "Content-Type": "image/png" },
};

const png = () => new Blob([new Uint8Array([1, 2, 3])], { type: "image/png" });

describe("saveImage", () => {
	it("reserves, uploads to S3 without cookies, then completes", async () => {
		const { calls, fetch } = fakeFetch(
			json(201, created),
			new Response(null, { status: 200 }),
			json(200, { id: "u1", status: "complete", memeId: null }),
		);
		const result = await saveImage({ origin, fetch }, png());
		expect(result).toEqual({ id: "u1", status: "complete", memeId: null });

		const [create, put, complete] = calls;
		expect(create?.url).toBe(`${origin}/api/uploads`);
		expect(create?.init).toMatchObject({
			method: "POST",
			credentials: "include",
			redirect: "manual",
		});
		expect(JSON.parse(String(create?.init.body))).toEqual({
			contentType: "image/png",
			size: 3,
		});

		expect(put?.url).toBe(uploadUrl);
		expect(put?.init).toMatchObject({
			method: "PUT",
			credentials: "omit",
			headers: { "Content-Type": "image/png" },
		});
		expect(put?.init.body).toBeInstanceOf(Blob);

		expect(complete?.url).toBe(`${origin}/api/uploads/u1/complete`);
		expect(complete?.init).toMatchObject({
			method: "POST",
			credentials: "include",
		});
	});

	it("preserves a grouped slot on retry and never falls back to an ungrouped upload", async () => {
		const hardSet = {
			id: "f8cd1acd-cc8c-4a2b-b511-b54a81e16dbf",
			count: 3,
			position: 1,
		};
		const unsupported = fakeFetch(json(201, created));
		await expect(
			saveImage({ origin, fetch: unsupported.fetch }, png(), hardSet),
		).rejects.toThrow("does not support grouped uploads");
		expect(unsupported.calls).toHaveLength(1);
		const upload = { ...created.upload, status: "complete" };
		const resumed = fakeFetch(
			json(201, { ...created, upload, hardSet }),
			json(200, upload),
		);
		await saveImage({ origin, fetch: resumed.fetch }, png(), hardSet);
		expect(JSON.parse(String(resumed.calls[0]?.init.body)).hardSet).toEqual(
			hardSet,
		);
		expect(resumed.calls.map((call) => call.url)).toEqual([
			`${origin}/api/uploads`,
			`${origin}/api/uploads/u1/complete`,
		]);
	});

	it("reports a sign-in redirect as signed out", async () => {
		const redirect = () =>
			Object.defineProperty(new Response(null, { status: 200 }), "type", {
				value: "opaqueredirect",
			});
		const { fetch } = fakeFetch(redirect);
		await expect(saveImage({ origin, fetch }, png())).rejects.toBeInstanceOf(
			SignedOutError,
		);
	});

	it("reports a 401 or an HTML sign-in page as signed out", async () => {
		await expect(
			saveImage({ origin, fetch: fakeFetch(json(401, {})).fetch }, png()),
		).rejects.toBeInstanceOf(SignedOutError);
		const page = new Response("<html>Sign in</html>", {
			headers: { "Content-Type": "text/html" },
		});
		await expect(
			saveImage({ origin, fetch: fakeFetch(page).fetch }, png()),
		).rejects.toBeInstanceOf(SignedOutError);
	});

	it("surfaces Jester's error message and code", async () => {
		const { fetch } = fakeFetch(
			json(422, {
				error: "unsupported_format",
				message: "Unsupported image format",
			}),
		);
		const error = await saveImage({ origin, fetch }, png()).catch((e) => e);
		expect(error).toBeInstanceOf(JesterError);
		expect(error).toMatchObject({
			message: "Unsupported image format",
			status: 422,
			code: "unsupported_format",
		});
	});

	it("refuses an insecure upload address", async () => {
		const { calls, fetch } = fakeFetch(
			json(201, { ...created, uploadUrl: "http://bucket.example.com/u1" }),
		);
		await expect(saveImage({ origin, fetch }, png())).rejects.toThrow(
			/insecure/,
		);
		expect(calls).toHaveLength(1);
	});

	it("reports a storage failure without completing", async () => {
		const { calls, fetch } = fakeFetch(
			json(201, created),
			new Response("denied", { status: 403 }),
		);
		await expect(saveImage({ origin, fetch }, png())).rejects.toThrow(
			/HTTP 403/,
		);
		expect(calls).toHaveLength(2);
	});

	it("rejects formats and sizes Jester can't store before calling it", async () => {
		const { calls, fetch } = fakeFetch();
		await expect(
			saveImage({ origin, fetch }, new Blob(["x"], { type: "image/avif" })),
		).rejects.toBeInstanceOf(JesterError);
		await expect(
			saveImage({ origin, fetch }, new Blob([], { type: "image/png" })),
		).rejects.toBeInstanceOf(JesterError);
		expect(calls).toHaveLength(0);
	});
});

describe("whoAmI", () => {
	it("reads /api/me with the session cookie", async () => {
		const { calls, fetch } = fakeFetch(json(200, { username: "vidur" }));
		await expect(whoAmI({ origin, fetch })).resolves.toEqual({
			username: "vidur",
		});
		expect(calls[0]?.url).toBe(`${origin}/api/me`);
		expect(calls[0]?.init).toMatchObject({
			method: "GET",
			credentials: "include",
		});
	});
});

describe("normalizeOrigin", () => {
	it("keeps only the origin", () => {
		expect(normalizeOrigin(" https://jester.example.com/memes?x=1 ")).toBe(
			"https://jester.example.com",
		);
	});

	it("allows HTTP only for a local server", () => {
		expect(normalizeOrigin("http://localhost:3000")).toBe(
			"http://localhost:3000",
		);
		expect(() => normalizeOrigin("http://jester.example.com")).toThrow(/HTTPS/);
		expect(() => normalizeOrigin("jester")).toThrow(/full address/);
	});
});
