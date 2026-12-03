import { execFileSync, spawnSync } from "node:child_process";
import { randomUUID } from "node:crypto";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import sharp from "sharp";
import { afterEach, beforeEach, expect, it } from "vitest";
import { GET as getSlideshow } from "@/app/api/posts/[id]/slideshow/route";
import { POST as handleComplete } from "@/app/api/uploads/[id]/complete/route";
import { POST as handleCreate } from "@/app/api/uploads/route";
import type { UploadCreatedDto } from "@/lib/api/types";
import { db } from "@/lib/db";
import { renderPost } from "@/lib/instagram/render";
import { importFromUpload } from "@/lib/media/import";
import { getMemeDetail, listMemes, patchMeme } from "@/lib/memes/service";
import { createPost, patchPost, publishNow } from "@/lib/posts/service";
import { instagramSlideshowKey, uploadKey } from "@/lib/s3";
import { describeWithDb, resetDb } from "@/test/helpers/db";
import { createMeme } from "@/test/helpers/factories";
import { apiRequest, json, routeParams, TEST_USER } from "@/test/helpers/http";
import { type FakeS3, installFakeS3 } from "@/test/helpers/s3";

describeWithDb("ordered hard sets", () => {
	let storage: FakeS3;
	beforeEach(async () => {
		await resetDb();
		storage = installFakeS3();
	});
	afterEach(() => storage.restore());

	const frame = (background: string) =>
		sharp({
			create: { width: 80, height: 200, channels: 3, background },
		})
			.png()
			.toBuffer();

	const reserve = (id: string, position: number, size: number, other = false) =>
		handleCreate(
			apiRequest("/api/uploads", {
				method: "POST",
				user: other ? { ...TEST_USER, sub: "other-member" } : TEST_USER,
				body: {
					contentType: "image/png",
					size,
					hardSet: { id, position, count: 2 },
				},
			}),
			{},
		);

	async function panel(id: string, position: number, bytes: Buffer) {
		const created = await reserve(id, position, bytes.length);
		expect(created.status).toBe(201);
		const { upload } = await json<UploadCreatedDto>(created);
		storage.upload(uploadKey(upload.id), bytes, "image/png");
		const complete = await handleComplete(
			apiRequest(`/api/uploads/${upload.id}/complete`, { method: "POST" }),
			routeParams({ id: upload.id }),
		);
		expect(complete.status).toBe(200);
		const result = await importFromUpload(upload.id);
		return { ...result, uploadId: upload.id };
	}

	async function approve(cover: string) {
		const { id } = await db().user.findUniqueOrThrow({
			where: { sub: TEST_USER.sub },
		});
		await patchMeme(
			cover,
			{ status: "approved" },
			{ ...TEST_USER, id, isAdmin: false },
		);
	}

	it("publishes one cover to the library only after both imports, including for matches in a hidden panel", async () => {
		const id = randomUUID();
		const firstBytes = await frame("#ff0000");
		const cover = await panel(id, 0, firstBytes);
		expect((await listMemes({ sort: "newest", limit: 60 })).items).toEqual([]);
		const replay = await json<UploadCreatedDto>(
			await reserve(id, 0, firstBytes.length),
		);
		expect(replay.upload).toMatchObject({
			id: cover.uploadId,
			status: "imported",
		});
		expect((await reserve(id, 1, firstBytes.length, true)).status).toBe(403);

		const reply = await panel(id, 1, await frame("#0000ff"));
		await db().meme.update({
			where: { id: reply.memeId },
			data: { description: "turquoise bicycle" },
		});
		expect(
			(
				await listMemes({ q: "bicycle", sort: "relevance", limit: 60 })
			).items.map((row) => row.id),
		).toEqual([cover.memeId]);
		expect((await getMemeDetail(cover.memeId)).hardSetMemberIds).toEqual([
			cover.memeId,
			reply.memeId,
		]);
		await approve(cover.memeId);
		expect(
			(
				await listMemes({ status: "approved", sort: "newest", limit: 60 })
			).items.map((row) => row.id),
		).toEqual([cover.memeId]);
	});

	it("rejects partial, mixed and reordered hard posts without restricting soft carousels", async () => {
		const id = randomUUID();
		const reply = await panel(id, 1, await frame("#0000ff"));
		const cover = await panel(id, 0, await frame("#ff0000"));
		await approve(cover.memeId);
		const single = await createMeme({ status: "approved" });
		await expect(createPost({ memeIds: [reply.memeId] })).rejects.toThrow(
			"saved order",
		);
		await expect(
			createPost({ memeIds: [cover.memeId, single.id] }),
		).rejects.toThrow("saved order");
		const post = await createPost({ memeIds: [cover.memeId] });
		expect(post.kind).toBe("carousel");
		expect(post.items.map((item) => item.meme.id)).toEqual([
			cover.memeId,
			reply.memeId,
		]);
		await expect(
			patchPost(post.id, { memeIds: [reply.memeId, cover.memeId] }),
		).rejects.toThrow("saved order");
		await expect(patchPost(post.id, { memeIds: [single.id] })).rejects.toThrow(
			"cannot be replaced",
		);
		const another = await createMeme({ status: "approved" });
		const soft = await createPost({ memeIds: [single.id, another.id] });
		expect((await patchPost(soft.id, { memeIds: [another.id] })).kind).toBe(
			"image",
		);
	});

	it("keeps Instagram music handoffs out of the scheduler and publish-now", async () => {
		const id = randomUUID();
		const cover = await panel(id, 0, await frame("#ff0000"));
		await panel(id, 1, await frame("#0000ff"));
		await approve(cover.memeId);
		const post = await createPost({
			memeIds: [cover.memeId],
			slideshow: { finishInInstagram: true, secondsPerPanel: 2 },
		});
		expect(post).toMatchObject({
			kind: "reel",
			status: "draft",
			slideshow: { finishInInstagram: true },
		});
		await expect(patchPost(post.id, { status: "queued" })).rejects.toThrow(
			"Finish this Reel",
		);
		await expect(publishNow(post.id)).rejects.toThrow("Finish this Reel");
	});

	const toolsAvailable = ["ffmpeg", "ffprobe"].every(
		(binary) =>
			spawnSync(binary, ["-version"], { stdio: "ignore" }).status === 0,
	);
	it.skipIf(!toolsAvailable)(
		"encodes and serves a 9:16 H.264 slideshow in reading order",
		async () => {
			const id = randomUUID();
			await panel(id, 1, await frame("#0000ff"));
			const cover = await panel(id, 0, await frame("#ff0000"));
			await approve(cover.memeId);
			const post = await createPost({
				memeIds: [cover.memeId],
				slideshow: { finishInInstagram: false, secondsPerPanel: 2 },
			});
			const key = instagramSlideshowKey(post.id);
			expect(await renderPost(post.id)).toEqual([key]);
			const object = storage.objects.get(key);
			expect(object?.contentType).toBe("video/mp4");
			expect(object?.body).toBeDefined();
			const dir = mkdtempSync(join(tmpdir(), "jester-reel-test-"));
			try {
				const file = join(dir, "preview.mp4");
				writeFileSync(file, object?.body ?? Buffer.alloc(0));
				const probe = JSON.parse(
					execFileSync(
						"ffprobe",
						["-v", "error", "-show_streams", "-of", "json", file],
						{ encoding: "utf8" },
					),
				);
				expect(probe.streams[0]).toMatchObject({
					width: 1080,
					height: 1920,
					codec_name: "h264",
					duration: "4.000000",
				});
				const pixelAt = (second: string) =>
					execFileSync("ffmpeg", [
						"-v",
						"error",
						"-ss",
						second,
						"-i",
						file,
						"-frames:v",
						"1",
						"-vf",
						"crop=2:2:540:960",
						"-pix_fmt",
						"rgb24",
						"-f",
						"rawvideo",
						"-",
					]);
				expect(pixelAt("1")[0]).toBeGreaterThan(240);
				expect(pixelAt("3")[2]).toBeGreaterThan(240);
			} finally {
				rmSync(dir, { recursive: true, force: true });
			}
			const response = await getSlideshow(
				apiRequest(`/api/posts/${post.id}/slideshow?download=1`),
				routeParams({ id: post.id }),
			);
			expect(response.status).toBe(302);
			expect(
				new URL(response.headers.get("Location") ?? "").searchParams.get(
					"response-content-disposition",
				),
			).toContain("attachment");
		},
		30_000,
	);
});
