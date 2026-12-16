import type { PostDetailDto } from "@/lib/api/types";
import { audit } from "@/lib/audit";
import {
	type IdempotentDraftFingerprint,
	runWithDraftIdempotency,
} from "@/lib/mcp/idempotency";
import { createPost, getPost } from "@/lib/posts/service";

export type CreateMcpDraftInput = {
	memeIds: string[];
	caption?: string;
	accountId?: string | null;
	idempotencyKey?: string;
};

/**
 * Draft-only MCP post creation. Never queues, schedules, or publishes.
 * Records createdById and an audit event for the human actor.
 */
export async function createMcpDraft(
	actorId: string,
	input: CreateMcpDraftInput,
): Promise<PostDetailDto> {
	const fingerprint: IdempotentDraftFingerprint = {
		memeIds: input.memeIds,
		caption: input.caption,
		accountId: input.accountId ?? null,
	};

	const postId = await runWithDraftIdempotency(
		actorId,
		input.idempotencyKey,
		fingerprint,
		async () => {
			const created = await createPost(
				{
					memeIds: input.memeIds,
					caption: input.caption,
					accountId: input.accountId,
					status: "draft",
				},
				actorId,
			);
			await audit({
				actorId,
				action: "mcp.draft.create",
				subjectType: "post",
				subjectId: created.id,
				data: { memeIds: input.memeIds },
			});
			return created.id;
		},
	);

	return getPost(postId);
}
