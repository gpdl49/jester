import type { IntrospectionClaims } from "@/lib/mcp/auth/introspection";
import { McpAuthError } from "@/lib/mcp/auth/types";
import {
	type McpConfig,
	mcpConfig,
	mcpIntrospectionUrl,
} from "@/lib/mcp/config";

export type ZitadelIntrospectionConfig = Pick<
	McpConfig,
	| "MCP_OIDC_ISSUER"
	| "MCP_OIDC_INTROSPECTION_CLIENT_ID"
	| "MCP_OIDC_INTROSPECTION_CLIENT_SECRET"
>;

function parseIntrospectionBody(body: unknown): IntrospectionClaims | null {
	if (!body || typeof body !== "object" || Array.isArray(body)) {
		return null;
	}
	const token = body as Record<string, unknown>;
	const iss = token.iss;
	const sub = token.sub;
	const client_id = token.client_id;
	if (
		token.active !== true ||
		typeof iss !== "string" ||
		typeof sub !== "string" ||
		!sub ||
		typeof client_id !== "string" ||
		!client_id
	) {
		return null;
	}
	let aud: string | string[];
	if (Array.isArray(token.aud)) {
		aud = token.aud.filter((v): v is string => typeof v === "string");
	} else if (typeof token.aud === "string") {
		aud = token.aud;
	} else {
		return null;
	}
	const exp =
		typeof token.exp === "number" && Number.isFinite(token.exp)
			? token.exp
			: undefined;
	if (exp !== undefined && exp <= Date.now() / 1000) {
		return null;
	}
	const claims: IntrospectionClaims = {
		active: true,
		iss,
		sub,
		aud,
		client_id,
		exp,
	};
	for (const [key, value] of Object.entries(token)) {
		if (
			key.startsWith("urn:zitadel:iam:org:project:") &&
			key.endsWith(":roles") &&
			value &&
			typeof value === "object"
		) {
			claims[key] = value as Record<string, Record<string, string>>;
		}
	}
	return claims;
}

export async function zitadelIntrospectAccessToken(
	accessToken: string,
	fetcher: typeof fetch = fetch,
	cfg = mcpConfig(),
): Promise<IntrospectionClaims | null> {
	const url = mcpIntrospectionUrl(cfg);
	const clientId = cfg.MCP_OIDC_INTROSPECTION_CLIENT_ID;
	const clientSecret = cfg.MCP_OIDC_INTROSPECTION_CLIENT_SECRET;
	if (!url || !clientId || !clientSecret) {
		throw new McpAuthError(
			503,
			"mcp_not_configured",
			"MCP OAuth introspection is not configured",
		);
	}

	const basic = Buffer.from(
		`${encodeURIComponent(clientId)}:${encodeURIComponent(clientSecret)}`,
	).toString("base64");

	let response: Response;
	try {
		response = await fetcher(url, {
			method: "POST",
			redirect: "error",
			cache: "no-store",
			signal: AbortSignal.timeout(10_000),
			headers: {
				Authorization: `Basic ${basic}`,
				"Content-Type": "application/x-www-form-urlencoded",
			},
			body: new URLSearchParams({
				token: accessToken,
				token_type_hint: "access_token",
			}),
		});
	} catch {
		throw new McpAuthError(
			503,
			"identity_unavailable",
			"Identity service is unavailable",
		);
	}

	if (!response.ok) {
		throw new McpAuthError(
			503,
			"identity_unavailable",
			"Identity service is unavailable",
		);
	}

	const parsed: unknown = await response.json();
	return parseIntrospectionBody(parsed);
}
