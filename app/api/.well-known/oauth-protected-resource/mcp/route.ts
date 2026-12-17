import { protectedResourceMetadata } from "@/lib/mcp/auth/metadata";

/** RFC 9728 metadata for the Jester MCP resource (unauthenticated). */
export async function GET(): Promise<Response> {
	return Response.json(protectedResourceMetadata());
}
