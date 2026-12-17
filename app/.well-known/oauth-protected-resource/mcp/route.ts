import { protectedResourceMetadata } from "@/lib/mcp/auth/metadata";
import { canonicalMcpBlocked } from "@/lib/mcp/host";

export const runtime = "nodejs";

/**
 * RFC 9728 protected resource metadata for the MCP resource host /mcp
 * (path-inserted; no root metadata document).
 */
export async function GET(request: Request): Promise<Response> {
	const blocked = canonicalMcpBlocked(request);
	if (blocked) {
		return blocked;
	}
	return Response.json(protectedResourceMetadata(), {
		headers: { "Cache-Control": "public, max-age=300" },
	});
}
