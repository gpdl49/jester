import {
	McpServer,
	WebStandardStreamableHTTPServerTransport,
} from "@modelcontextprotocol/server";
import { authenticateMcpRequest } from "@/lib/mcp/auth/request";
import { McpAuthError } from "@/lib/mcp/auth/types";
import { registerJesterMcpTools } from "@/lib/mcp/tools";

export function mcpAuthErrorResponse(err: McpAuthError): Response {
	const body = { error: err.error, message: err.message };
	return Response.json(body, {
		status: err.status,
		headers: err.headers,
	});
}

export async function handleMcpRequest(request: Request): Promise<Response> {
	try {
		const { viewer } = await authenticateMcpRequest(request);

		const server = new McpServer({
			name: "jester",
			version: "0.1.0",
		});
		registerJesterMcpTools(server, viewer);

		const transport = new WebStandardStreamableHTTPServerTransport({
			sessionIdGenerator: undefined,
			enableJsonResponse: true,
		});
		await server.connect(transport);
		return transport.handleRequest(request);
	} catch (err) {
		if (err instanceof McpAuthError) {
			return mcpAuthErrorResponse(err);
		}
		throw err;
	}
}
