import { errorResponse, featureDisabled } from "@/lib/http/errors";
import { protectedResourceMetadata } from "@/lib/mcp/auth/metadata";
import { mcpConfig } from "@/lib/mcp/config";
import { handleMcpRequest } from "@/lib/mcp/handler";

export const runtime = "nodejs";

/** OAuth protected resource metadata (RFC 9728). */
export async function GET(request: Request): Promise<Response> {
	const url = new URL(request.url);
	if (url.searchParams.get("metadata") === "1") {
		return Response.json(protectedResourceMetadata());
	}
	return handleMcpRequest(request);
}

export async function POST(request: Request): Promise<Response> {
	return handleMcpRequest(request);
}

export async function DELETE(request: Request): Promise<Response> {
	if (!mcpConfig().MCP_EXPOSURE_ENABLED) {
		return errorResponse(featureDisabled("MCP"));
	}
	return handleMcpRequest(request);
}
