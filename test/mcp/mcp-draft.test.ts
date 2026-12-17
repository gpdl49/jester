import { beforeEach, expect, it } from "vitest";
import type { User } from "@/lib/auth";
import { db } from "@/lib/db";
import { createMcpDraft } from "@/lib/mcp/services/draft";
import { describeWithDb, resetDb } from "../helpers/db";
import { createMeme } from "../helpers/factories";
import { userId } from "../helpers/users";

describeWithDb("createMcpDraft idempotency", () => {
	beforeEach(async () => {
		await resetDb();
	});

	it("attributes the draft to the human and retries idempotently", async () => {
		const actorId = await userId({
			sub: "carol",
			email: "carol@example.com",
			username: "carol",
			groups: ["jester"],
		} satisfies User);
		const meme = await createMeme({ status: "approved" });

		const first = await createMcpDraft(actorId, {
			memeIds: [meme.id],
			idempotencyKey: "draft-key-001",
		});
		expect(first.status).toBe("draft");
		expect(first.createdBy?.id).toBe(actorId);

		const second = await createMcpDraft(actorId, {
			memeIds: [meme.id],
			idempotencyKey: "draft-key-001",
		});
		expect(second.id).toBe(first.id);

		const posts = await db().post.findMany();
		expect(posts).toHaveLength(1);
	});

	it("rejects idempotency key reuse with a different body", async () => {
		const actorId = await userId({
			sub: "dave",
			email: "dave@example.com",
			username: "dave",
			groups: ["jester"],
		} satisfies User);
		const m1 = await createMeme({ status: "approved" });
		const m2 = await createMeme({ status: "approved" });

		await createMcpDraft(actorId, {
			memeIds: [m1.id],
			idempotencyKey: "draft-key-002",
		});

		await expect(
			createMcpDraft(actorId, {
				memeIds: [m2.id],
				idempotencyKey: "draft-key-002",
			}),
		).rejects.toMatchObject({ code: "idempotency_key_reused" });
	});
});
