import { z } from "zod";

export const MAX_HARD_SET_PANELS = 20;

const hardSetSchema = z
	.object({
		id: z.uuid(),
		position: z.number().int().min(0),
		count: z.number().int().min(2).max(MAX_HARD_SET_PANELS),
	})
	.refine(
		(set) => set.position < set.count,
		"Panel position is outside the set",
	);

export const createUploadSchema = z.object({
	contentType: z.string(),
	size: z.number().int(),
	hardSet: hardSetSchema.optional(),
});

export type CreateUploadInput = z.infer<typeof createUploadSchema>;
