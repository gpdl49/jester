import { errorResponse, featureDisabled } from "@/lib/http/errors";
import { protectedResourceMetadata } from "@/lib/mcp/auth/metadata";
import { mcpConfig } from "@/lib/mcp/config";
import { handleMcpRequest } from "@/lib/mcp/handler";
import { canonicalMcpBlocked } from "@/lib/mcp/host";

export const dynamic = "force-dynamic";

export const runtime = "nodejs";

/**
 * Canonical MCP endpoint (docs/mcp.md). Reached through the native gateway on
 * jester-mcp.vidur.xyz; wrong host or disabled exposure → 404.
 */
export async function GET(request: Request): Promise<Response> {
	const blocked = canonicalMcpBlocked(request);
	if (blocked) {
		return blocked;
	}
	const url = new URL(request.url);
	if (url.searchParams.get("metadata") === "1") {
		return Response.json(protectedResourceMetadata());
	}
	return handleMcpRequest(request);
}

export async function POST(request: Request): Promise<Response> {
	const blocked = canonicalMcpBlocked(request);
	if (blocked) {
		return blocked;
	}
	return handleMcpRequest(request);
}

export async function DELETE(request: Request): Promise<Response> {
	const blocked = canonicalMcpBlocked(request);
	if (blocked) {
		return blocked;
	}
	if (!mcpConfig().MCP_EXPOSURE_ENABLED) {
		return errorResponse(featureDisabled("MCP"));
	}
	return handleMcpRequest(request);
}
