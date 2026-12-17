import { createHash } from "node:crypto";
import { audit } from "@/lib/audit";
import { db } from "@/lib/db";
import { unprocessable } from "@/lib/http/errors";

const ACTION = "mcp.create_draft";

export type IdempotentDraftFingerprint = {
	memeIds: string[];
	caption?: string;
	accountId?: string | null;
};

function bodyHash(input: IdempotentDraftFingerprint): string {
	const normalized = {
		memeIds: [...input.memeIds].sort(),
		caption: input.caption ?? null,
		accountId: input.accountId ?? null,
	};
	return createHash("sha256").update(JSON.stringify(normalized)).digest("hex");
}

function lockKey(actorId: string, idempotencyKey: string): bigint {
	const hash = createHash("sha256")
		.update(`${actorId}:${idempotencyKey}`)
		.digest();
	return hash.readBigInt64BE(0);
}

type StoredRecord = {
	postId: string;
	bodyHash: string;
};

async function findStored(
	actorId: string,
	idempotencyKey: string,
): Promise<StoredRecord | null> {
	const rows = await db().auditEvent.findMany({
		where: {
			actorId,
			action: ACTION,
		},
		orderBy: { at: "desc" },
		take: 100,
	});
	for (const row of rows) {
		const data = row.data as Record<string, unknown>;
		if (data.idempotencyKey !== idempotencyKey) {
			continue;
		}
		const postId = data.postId;
		const storedHash = data.bodyHash;
		if (typeof postId === "string" && typeof storedHash === "string") {
			return { postId, bodyHash: storedHash };
		}
	}
	return null;
}

/**
 * Serializes draft creation per (actor, Idempotency-Key). Retries with the same
 * key and body return the original post id; a new body yields 422.
 */
export async function runWithDraftIdempotency(
	actorId: string,
	idempotencyKey: string | undefined,
	fingerprint: IdempotentDraftFingerprint,
	createPostId: () => Promise<string>,
): Promise<string> {
	if (!idempotencyKey?.trim()) {
		return createPostId();
	}

	const key = idempotencyKey.trim();
	const hash = bodyHash(fingerprint);
	const lock = lockKey(actorId, key);

	await db().$executeRaw`SELECT pg_advisory_lock(${lock})`;
	try {
		const existing = await findStored(actorId, key);
		if (existing) {
			if (existing.bodyHash !== hash) {
				throw unprocessable(
					"Idempotency-Key was already used with a different request body",
					"idempotency_key_reused",
				);
			}
			return existing.postId;
		}

		const postId = await createPostId();
		await audit({
			actorId,
			action: ACTION,
			subjectType: "post",
			subjectId: postId,
			data: {
				idempotencyKey: key,
				bodyHash: hash,
				postId,
			},
		});
		return postId;
	} finally {
		await db().$executeRaw`SELECT pg_advisory_unlock(${lock})`;
	}
}
