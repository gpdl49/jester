import type { McpServer } from "@modelcontextprotocol/server";
import { z } from "zod";
import type { Viewer } from "@/lib/auth";
import { ApiError, toErrorBody } from "@/lib/http/errors";
import { postingCalendarPreview } from "@/lib/mcp/services/calendar";
import { createMcpDraft } from "@/lib/mcp/services/draft";
import { searchMemesForMcp } from "@/lib/mcp/services/search";

function toolError(err: unknown): {
	content: { type: "text"; text: string }[];
	isError: true;
} {
	if (err instanceof ApiError) {
		const { body } = toErrorBody(err);
		return {
			content: [
				{
					type: "text",
					text: JSON.stringify(body),
				},
			],
			isError: true,
		};
	}
	return {
		content: [
			{
				type: "text",
				text: JSON.stringify({
					error: "internal",
					message: err instanceof Error ? err.message : "Unknown error",
				}),
			},
		],
		isError: true,
	};
}

function jsonResult(data: unknown): {
	content: { type: "text"; text: string }[];
} {
	return {
		content: [{ type: "text", text: JSON.stringify(data, null, 2) }],
	};
}

export function registerJesterMcpTools(
	server: McpServer,
	viewer: Viewer,
): void {
	server.registerTool(
		"jester_search_memes",
		{
			description:
				"Search the approved meme library (full-text, filters). Does not change triage or publishing state.",
			inputSchema: z.object({
				q: z.string().min(1).optional().describe("Full-text search query"),
				status: z
					.enum(["inbox", "approved", "rejected", "archived"])
					.optional(),
				tag: z.string().optional(),
				template: z.string().optional(),
				minPostability: z.number().int().min(0).max(100).optional(),
				cursor: z.string().optional(),
				limit: z.number().int().min(1).max(60).optional(),
			}),
		},
		async (input) => {
			try {
				const page = await searchMemesForMcp(input);
				return jsonResult(page);
			} catch (err) {
				return toolError(err);
			}
		},
	);

	server.registerTool(
		"jester_posting_calendar_preview",
		{
			description:
				"Preview upcoming posting slots and which queued posts would fill them (read-only).",
			inputSchema: z.object({
				days: z
					.number()
					.int()
					.min(1)
					.max(60)
					.optional()
					.describe("Days ahead (default 14)"),
			}),
		},
		async ({ days }) => {
			try {
				const preview = await postingCalendarPreview(days ?? 14);
				return jsonResult(preview);
			} catch (err) {
				return toolError(err);
			}
		},
	);

	server.registerTool(
		"jester_create_draft",
		{
			description:
				"Create a draft post attributed to the signed-in human. Does not queue, schedule, or publish. idempotencyKey is required for safe retries after ambiguous failures.",
			inputSchema: z.object({
				memeIds: z
					.array(z.string().uuid())
					.min(1)
					.max(10)
					.describe("Approved meme ids (carousel up to 10)"),
				caption: z.string().optional(),
				accountId: z.string().uuid().nullable().optional(),
				idempotencyKey: z
					.string()
					.min(8)
					.max(200)
					.describe("Stable key so retries return the same draft"),
			}),
		},
		async (input) => {
			try {
				const detail = await createMcpDraft(viewer.id, {
					memeIds: input.memeIds,
					caption: input.caption,
					accountId: input.accountId,
					idempotencyKey: input.idempotencyKey,
				});
				return jsonResult(detail);
			} catch (err) {
				return toolError(err);
			}
		},
	);
}
