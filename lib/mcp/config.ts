import { z } from "zod";

/**
 * MCP runtime configuration. Intentionally separate from lib/env.ts (frozen):
 * production exposure stays off until Homestacks finalizes the Zitadel MCP
 * project, audience and client IDs.
 */

const optional = <T extends z.ZodType>(schema: T) =>
	z.preprocess(
		(v) => (v === "" || v === undefined ? undefined : v),
		schema.optional(),
	);

const bool = (fallback: "true" | "false") =>
	z.preprocess(
		(v) => (v === "" || v === undefined ? fallback : v),
		z.enum(["true", "false"]).transform((v) => v === "true"),
	);

const configSchema = z
	.object({
		MCP_EXPOSURE_ENABLED: bool("false"),
		/** Resource metadata URL (RFC 9728); defaults to PUBLIC_URL + /api/mcp */
		MCP_RESOURCE_URL: optional(z.string().url()),
		MCP_OIDC_ISSUER: optional(z.string().url()),
		MCP_OIDC_AUDIENCE: optional(z.string().min(1)),
		MCP_OIDC_ALLOWED_CLIENT_IDS: optional(z.string().min(1)),
		PUBLIC_URL: z.preprocess(
			(v) => (v === "" || v === undefined ? "http://localhost:3000" : v),
			z.url(),
		),
		REQUIRED_GROUP: z.preprocess(
			(v) => (v === "" || v === undefined ? "jester" : v),
			z.string().min(1),
		),
		ADMIN_GROUP: z.preprocess(
			(v) => (v === "" || v === undefined ? "jester-admin" : v),
			z.string().min(1),
		),
	})
	.superRefine((cfg, ctx) => {
		if (!cfg.MCP_EXPOSURE_ENABLED) {
			return;
		}
		for (const [key, message] of [
			["MCP_OIDC_ISSUER", "required when MCP_EXPOSURE_ENABLED"],
			["MCP_OIDC_AUDIENCE", "required when MCP_EXPOSURE_ENABLED"],
			["MCP_OIDC_ALLOWED_CLIENT_IDS", "required when MCP_EXPOSURE_ENABLED"],
		] as const) {
			if (!cfg[key]) {
				ctx.addIssue({ code: "custom", path: [key], message });
			}
		}
	});

export type McpConfig = z.output<typeof configSchema>;

let cached: McpConfig | undefined;

export function mcpConfig(): McpConfig {
	if (!cached) {
		cached = configSchema.parse(process.env);
	}
	return cached;
}

/** Clears the lazy parse cache (tests). */
export function resetMcpConfigCache(): void {
	cached = undefined;
}

export function mcpResourceUrl(cfg = mcpConfig()): string {
	return cfg.MCP_RESOURCE_URL ?? `${cfg.PUBLIC_URL.replace(/\/$/, "")}/api/mcp`;
}

export function mcpAllowedClientIds(cfg = mcpConfig()): string[] {
	const raw = cfg.MCP_OIDC_ALLOWED_CLIENT_IDS;
	if (!raw) {
		return [];
	}
	return [
		...new Set(
			raw
				.split(",")
				.map((s) => s.trim())
				.filter(Boolean),
		),
	];
}
