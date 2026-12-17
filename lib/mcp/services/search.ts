import type { MemeSummaryDto, Paged } from "@/lib/api/types";
import { memeListQuerySchema } from "@/lib/memes/schema";
import { listMemes } from "@/lib/memes/service";

export type SearchMemesInput = {
	q?: string;
	status?: "inbox" | "approved" | "rejected" | "archived";
	tag?: string;
	template?: string;
	minPostability?: number;
	cursor?: string;
	limit?: number;
};

export async function searchMemesForMcp(
	input: SearchMemesInput,
): Promise<Paged<MemeSummaryDto>> {
	const parsed = memeListQuerySchema.parse({
		...input,
		sort: input.q ? "relevance" : "newest",
		limit: input.limit ?? 30,
	});
	return listMemes(parsed);
}
