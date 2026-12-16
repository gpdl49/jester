import type { Viewer } from "@/lib/auth";
import { unauthorizedHeaders } from "@/lib/mcp/auth/metadata";
import { getMcpAppPolicy } from "@/lib/mcp/auth/policy";
import { McpAuthError, type VerifiedAccessToken } from "@/lib/mcp/auth/types";
import { getAccessTokenVerifier } from "@/lib/mcp/auth/verify";
import { mcpConfig } from "@/lib/mcp/config";

function parseBearer(header: string | null): string | null {
	if (!header) {
		return null;
	}
	const m = /^Bearer\s+(\S+)\s*$/i.exec(header);
	return m?.[1] ?? null;
}

export type McpRequestAuth = {
	viewer: Viewer;
	identity: VerifiedAccessToken;
};

export async function authenticateMcpRequest(
	request: Request,
): Promise<McpRequestAuth> {
	if (!mcpConfig().MCP_EXPOSURE_ENABLED) {
		throw new McpAuthError(503, "feature_disabled", "MCP exposure is disabled");
	}

	const token = parseBearer(request.headers.get("authorization"));
	if (!token) {
		throw new McpAuthError(
			401,
			"invalid_token",
			"Missing Bearer access token",
			unauthorizedHeaders(),
		);
	}

	let identity: VerifiedAccessToken;
	try {
		identity = await getAccessTokenVerifier().verify(token);
	} catch (err) {
		if (err instanceof McpAuthError) {
			if (err.status === 401 && !err.headers) {
				throw new McpAuthError(
					401,
					err.error,
					err.message,
					unauthorizedHeaders(),
				);
			}
			throw err;
		}
		throw new McpAuthError(
			401,
			"invalid_token",
			"Invalid access token",
			unauthorizedHeaders(),
		);
	}

	const viewer = await getMcpAppPolicy().authorize(identity);
	return { viewer, identity };
}
