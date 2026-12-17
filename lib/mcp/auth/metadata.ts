import { mcpConfig, mcpResourceUrl } from "@/lib/mcp/config";
import { mcpResourceMetadataUrl } from "@/lib/mcp/host";

/**
 * WWW-Authenticate and Link headers for MCP clients (RFC 9728 protected resource
 * metadata). Issuer and authorization_servers are wired when exposure is enabled.
 */
export function unauthorizedHeaders(): Record<string, string> {
	const cfg = mcpConfig();
	const metadataUrl = mcpResourceMetadataUrl(cfg);
	const headers: Record<string, string> = {
		Link: `<${metadataUrl}>; rel="oauth-protected-resource"`,
	};
	if (cfg.MCP_OIDC_ISSUER) {
		headers["WWW-Authenticate"] =
			`Bearer error="invalid_token", resource_metadata="${metadataUrl}"`;
	} else {
		headers["WWW-Authenticate"] =
			`Bearer error="invalid_token", resource_metadata="${metadataUrl}"`;
	}
	return headers;
}

export function protectedResourceMetadata(): Record<string, unknown> {
	const cfg = mcpConfig();
	const resource = mcpResourceUrl(cfg);
	const doc: Record<string, unknown> = {
		resource,
	};
	if (cfg.MCP_OIDC_ISSUER) {
		doc.authorization_servers = [cfg.MCP_OIDC_ISSUER];
		doc.bearer_methods_supported = ["header"];
		const scopes = ["openid", "offline_access"];
		if (cfg.MCP_OIDC_INTROSPECTION_CLIENT_ID) {
			scopes.push(
				`urn:zitadel:iam:org:project:id:${cfg.MCP_OIDC_INTROSPECTION_CLIENT_ID}:aud`,
			);
		}
		doc.scopes_supported = scopes;
	}
	return doc;
}
