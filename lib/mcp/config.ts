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

const withDefault = <T extends z.ZodType>(schema: T, fallback: z.input<T>) =>
	z.preprocess((v) => (v === "" || v === undefined ? fallback : v), schema);

const configSchema = z
	.object({
		MCP_EXPOSURE_ENABLED: bool("false"),
		/** `test` accepts synthetic test: tokens; `zitadel` uses OAuth introspection. */
		MCP_VERIFIER_MODE: withDefault(z.enum(["test", "zitadel"]), "test"),
		/** Resource metadata URL (RFC 9728); defaults to PUBLIC_URL + /api/mcp */
		MCP_RESOURCE_URL: optional(z.string().url()),
		MCP_OIDC_ISSUER: optional(z.string().url()),
		/** Dedicated jester-mcp Zitadel project id (must be in token aud). */
		MCP_OIDC_AUDIENCE: optional(z.string().min(1)),
		/** jester-mcp-api project/app aud from urn:zitadel:iam:org:project:id:<api-client-id>:aud scope. */
		MCP_OIDC_API_AUDIENCE: optional(z.string().min(1)),
		MCP_OIDC_ALLOWED_CLIENT_IDS: optional(z.string().min(1)),
		MCP_OIDC_INTROSPECTION_URL: optional(z.string().url()),
		MCP_OIDC_INTROSPECTION_CLIENT_ID: optional(z.string().min(1)),
		MCP_OIDC_INTROSPECTION_CLIENT_SECRET: optional(z.string().min(1)),
		/** API origin for user profile and grant search (defaults to MCP_OIDC_ISSUER). */
		MCP_ZITADEL_API_ORIGIN: optional(z.string().url()),
		/** Provisional; off until Wardrobe proves least-privilege reader (auth thread). */
		MCP_ROLE_READER_ENABLED: bool("false"),
		/** Homestacks role project id for urn:…:project:<id>:roles introspection claim (not token aud). */
		MCP_HOMESTACKS_ROLE_PROJECT_ID: optional(z.string().min(1)),
		/** Organisation id each accepted role grant must name (Homestacks org). */
		MCP_HOMESTACKS_ROLE_ORG_ID: optional(z.string().min(1)),
		MCP_ROLE_READER_TOKEN: optional(z.string().min(1)),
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
		if (cfg.MCP_VERIFIER_MODE === "zitadel") {
			for (const [key, message] of [
				["MCP_OIDC_API_AUDIENCE", "required when MCP_VERIFIER_MODE=zitadel"],
				[
					"MCP_HOMESTACKS_ROLE_PROJECT_ID",
					"required when MCP_VERIFIER_MODE=zitadel",
				],
				[
					"MCP_HOMESTACKS_ROLE_ORG_ID",
					"required when MCP_VERIFIER_MODE=zitadel",
				],
			] as const) {
				if (!cfg[key]) {
					ctx.addIssue({ code: "custom", path: [key], message });
				}
			}
			for (const [key, message] of [
				[
					"MCP_OIDC_INTROSPECTION_CLIENT_ID",
					"required when MCP_VERIFIER_MODE=zitadel",
				],
				[
					"MCP_OIDC_INTROSPECTION_CLIENT_SECRET",
					"required when MCP_VERIFIER_MODE=zitadel",
				],
			] as const) {
				if (!cfg[key]) {
					ctx.addIssue({ code: "custom", path: [key], message });
				}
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

export function mcpIntrospectionUrl(cfg = mcpConfig()): string | undefined {
	if (cfg.MCP_OIDC_INTROSPECTION_URL) {
		return cfg.MCP_OIDC_INTROSPECTION_URL;
	}
	if (cfg.MCP_OIDC_ISSUER) {
		return `${cfg.MCP_OIDC_ISSUER.replace(/\/$/, "")}/oauth/v2/introspect`;
	}
	return undefined;
}

export function mcpZitadelApiOrigin(cfg = mcpConfig()): string | undefined {
	return cfg.MCP_ZITADEL_API_ORIGIN ?? cfg.MCP_OIDC_ISSUER;
}

export function mcpRoleReaderConfigured(cfg = mcpConfig()): boolean {
	return Boolean(
		cfg.MCP_ROLE_READER_ENABLED &&
			cfg.MCP_ROLE_READER_TOKEN &&
			cfg.MCP_HOMESTACKS_ROLE_PROJECT_ID,
	);
}

export function mcpRequiredTokenAudiences(cfg = mcpConfig()): string[] {
	return [cfg.MCP_OIDC_AUDIENCE, cfg.MCP_OIDC_API_AUDIENCE].filter(
		(v): v is string => Boolean(v),
	);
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
