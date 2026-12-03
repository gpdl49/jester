import type {
	UploadCreatedDto,
	UploadDto,
	UploadStatus,
} from "@/lib/api/types";
import { audit } from "@/lib/audit";
import type { Viewer } from "@/lib/auth";
import { db } from "@/lib/db";
import {
	badRequest,
	conflict,
	forbidden,
	notFound,
	unprocessable,
} from "@/lib/http/errors";
import { importHardSetPanel } from "@/lib/jobs/definitions/import-hard-set-panel";
import { importUpload } from "@/lib/jobs/definitions/import-upload";
import { enqueue } from "@/lib/jobs/queue";
import type { CreateUploadInput } from "@/lib/media/schema";
import {
	headObject,
	MAX_UPLOAD_BYTES,
	MEDIA_VARIANTS,
	type MediaVariant,
	memeKey,
	presignGet,
	presignPut,
	UPLOAD_CONTENT_TYPES,
	uploadKey,
} from "@/lib/s3";

export function toUploadDto(upload: {
	id: string;
	contentType: string;
	size: number;
	status: string;
	memeId: string | null;
	error: string | null;
	createdAt: Date;
}): UploadDto {
	return {
		id: upload.id,
		contentType: upload.contentType,
		size: upload.size,
		status: upload.status as UploadStatus,
		memeId: upload.memeId,
		error: upload.error,
		createdAt: upload.createdAt.toISOString(),
	};
}

/**
 * Creates a direct upload record and returns a presigned S3 PUT URL.
 * Validates contentType ∈ [jpg, png, webp, gif] (422 unsupported_format)
 * and size ≤ 25 MiB (422 too_large).
 */
export async function createUpload(
	input: CreateUploadInput,
	user: Viewer,
): Promise<UploadCreatedDto> {
	const allowedTypes = UPLOAD_CONTENT_TYPES as readonly string[];
	if (!allowedTypes.includes(input.contentType)) {
		throw unprocessable("Unsupported image format", "unsupported_format");
	}

	if (input.size <= 0 || input.size > MAX_UPLOAD_BYTES) {
		throw unprocessable("File exceeds 25 MiB limit", "too_large");
	}

	const data = {
		uploaderId: user.id,
		contentType: input.contentType,
		size: input.size,
	};
	const set = input.hardSet;
	const upload = set
		? await db().$transaction(async (tx) => {
				const created = await tx.hardSet.createMany({
					data: { id: set.id, uploaderId: user.id, panelCount: set.count },
					skipDuplicates: true,
				});
				const group = await tx.hardSet.findUniqueOrThrow({
					where: { id: set.id },
				});
				if (group.uploaderId !== user.id)
					throw forbidden("Only the uploader may add panels to this set");
				if (group.panelCount !== set.count)
					throw conflict("The number of panels in this set cannot change");
				if (created.count) {
					await audit(
						{
							actorId: user.id,
							action: "hardSet.create",
							subjectType: "hardSet",
							subjectId: set.id,
							data: { count: set.count },
						},
						tx,
					);
				}
				const slot = { hardSetId: set.id, hardSetPosition: set.position };
				await tx.upload.createMany({
					data: { ...data, ...slot },
					skipDuplicates: true,
				});
				const reserved = await tx.upload.findUniqueOrThrow({
					where: { hardSetId_hardSetPosition: slot },
				});
				if (reserved.status === "failed" && !reserved.memeId) {
					return tx.upload.update({
						where: { id: reserved.id },
						data: { ...data, status: "pending", error: null },
					});
				}
				if (
					reserved.size !== data.size ||
					reserved.contentType !== data.contentType
				) {
					throw conflict("This panel position already has a different upload");
				}
				return reserved;
			})
		: await db().upload.create({ data });

	const presigned = await presignPut(uploadKey(upload.id), input.contentType);

	return {
		upload: toUploadDto(upload),
		...(set ? { hardSet: set } : {}),
		uploadUrl: presigned.url,
		uploadHeaders: presigned.headers,
	};
}

/**
 * Completes a direct upload:
 * - Checks HeadObject in S3 matches declared size, else 409 conflict.
 * - Idempotent if already complete or imported.
 * - Only the uploader or an admin can complete.
 * - Sets status complete and enqueues import.upload.
 */
export async function completeUpload(
	uploadId: string,
	user: Viewer,
): Promise<UploadDto> {
	const upload = await db().upload.findUnique({ where: { id: uploadId } });
	if (!upload) {
		throw notFound("Upload not found");
	}

	if (upload.uploaderId !== user.id && !user.isAdmin) {
		throw forbidden("Only the uploader or an admin can complete this upload");
	}

	if (upload.status === "complete" || upload.status === "imported") {
		if (upload.hardSetId && upload.status === "complete") {
			await enqueue(
				importHardSetPanel,
				{ uploadId: upload.id },
				{ singletonKey: upload.id },
			);
		}
		return toUploadDto(upload);
	}

	const head = await headObject(uploadKey(upload.id));
	if (!head || head.size !== upload.size) {
		if (upload.hardSetId && upload.status === "failed")
			return toUploadDto(upload);
		throw conflict(
			"Uploaded file does not match declared size or was not uploaded",
		);
	}

	// The transition is part of the UPDATE, so of several concurrent callers
	// only the one that makes it enqueues the import.
	const { count } = await db().upload.updateMany({
		where: { id: upload.id, status: { in: ["pending", "failed"] } },
		data: { status: "complete" },
	});
	const updated = await db().upload.findUnique({ where: { id: upload.id } });
	if (!updated) {
		throw notFound("Upload not found");
	}
	if (count === 1) {
		if (upload.hardSetId) {
			await enqueue(
				importHardSetPanel,
				{ uploadId: upload.id },
				{ singletonKey: upload.id },
			);
		} else {
			await enqueue(importUpload, { uploadId: upload.id });
		}
	}

	return toUploadDto(updated);
}

/**
 * Returns the upload status for the uploader or an admin.
 */
export async function getUpload(
	uploadId: string,
	user: Viewer,
): Promise<UploadDto> {
	const upload = await db().upload.findUnique({ where: { id: uploadId } });
	if (!upload) {
		throw notFound("Upload not found");
	}

	if (upload.uploaderId !== user.id && !user.isAdmin) {
		throw forbidden("Only the uploader or an admin can view this upload");
	}

	return toUploadDto(upload);
}

/**
 * Returns a presigned GET URL for a meme media variant (original, display, thumb).
 * - 400 for an unknown variant.
 * - 404 if meme does not exist.
 * - 404 for display/thumb until renditionsReady is true.
 */
export async function getMediaRedirectUrl(
	memeId: string,
	variant: string,
): Promise<string> {
	if (!MEDIA_VARIANTS.includes(variant as MediaVariant)) {
		throw badRequest(`Unknown media variant: ${variant}`);
	}

	const meme = await db().meme.findUnique({ where: { id: memeId } });
	if (!meme) {
		throw notFound("Meme not found");
	}

	if ((variant === "display" || variant === "thumb") && !meme.renditionsReady) {
		throw notFound("Renditions not ready");
	}

	const key = memeKey(meme.id, variant as MediaVariant, meme.contentType);
	return presignGet(key, { expiresIn: 300 });
}
