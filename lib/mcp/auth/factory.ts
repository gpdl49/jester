import type { AccessTokenIntrospector } from "@/lib/mcp/auth/introspection";
import {
	createIntrospectionVerifier,
	testTokenIntrospection,
} from "@/lib/mcp/auth/introspection";
import type { AccessTokenVerifier } from "@/lib/mcp/auth/types";
import { zitadelIntrospectAccessToken } from "@/lib/mcp/auth/zitadel";
import { mcpConfig } from "@/lib/mcp/config";

export function createDefaultIntrospector(
	fetcher: typeof fetch = fetch,
): AccessTokenIntrospector {
	const cfg = mcpConfig();
	if (cfg.MCP_VERIFIER_MODE === "zitadel") {
		return {
			async introspect(token) {
				return zitadelIntrospectAccessToken(token, fetcher, cfg);
			},
		};
	}
	return {
		async introspect(token) {
			return testTokenIntrospection(token);
		},
	};
}

export function createDefaultAccessTokenVerifier(
	fetcher: typeof fetch = fetch,
): AccessTokenVerifier {
	return createIntrospectionVerifier(createDefaultIntrospector(fetcher));
}
