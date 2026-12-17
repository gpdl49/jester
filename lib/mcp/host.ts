import { mcpConfig, mcpResourceUrl } from "@/lib/mcp/config";

/** Host the canonical MCP resource answers on (from MCP_RESOURCE_URL). */
export function mcpResourceHost(cfg = mcpConfig()): string | undefined {
	if (!cfg.MCP_RESOURCE_URL) {
		return undefined;
	}
	return new URL(cfg.MCP_RESOURCE_URL).host.toLowerCase();
}

/** RFC 9728 path-inserted metadata URL for the MCP resource. */
export function mcpResourceMetadataUrl(cfg = mcpConfig()): string {
	const resource = new URL(mcpResourceUrl(cfg));
	return new URL(
		`/.well-known/oauth-protected-resource${resource.pathname}`,
		resource,
	).toString();
}

/** Whether the request arrived on the MCP resource host (gateway-forwarded). */
export function onMcpResourceHost(
	request: Request,
	cfg = mcpConfig(),
): boolean {
	const expected = mcpResourceHost(cfg);
	if (!expected) {
		return true;
	}
	return request.headers.get("host")?.toLowerCase() === expected;
}

export function mcpNotFound(): Response {
	return Response.json(
		{ error: "not_found", message: "Not found" },
		{ status: 404, headers: { "Cache-Control": "no-store" } },
	);
}

/** Canonical routes only: 404 while exposure is off or on the wrong host. */
export function canonicalMcpBlocked(request: Request): Response | null {
	if (!mcpConfig().MCP_EXPOSURE_ENABLED) {
		return mcpNotFound();
	}
	if (!onMcpResourceHost(request)) {
		return mcpNotFound();
	}
	return null;
}
