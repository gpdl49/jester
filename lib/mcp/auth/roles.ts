import { McpAuthError } from "@/lib/mcp/auth/types";
import {
	mcpConfig,
	mcpRoleReaderConfigured,
	mcpZitadelApiOrigin,
} from "@/lib/mcp/config";

/**
 * Deprecated Management grant search + PAT (rejected in auth proof). Prefer
 * project-scoped roles on live introspection (`roles-from-introspection.ts`).
 */
export type McpRoleReader = {
	/** Current Homestacks project role keys (e.g. jester, jester-admin). */
	roleKeysForSub(sub: string): Promise<string[]>;
};

type GrantSearchResult = {
	result?: Array<{
		roleKeys?: string[];
		state?: string;
		projectId?: string;
	}>;
};

export function createHomestacksGrantRoleReader(
	fetcher: typeof fetch = fetch,
): McpRoleReader {
	return {
		async roleKeysForSub(sub: string): Promise<string[]> {
			const cfg = mcpConfig();
			if (!mcpRoleReaderConfigured(cfg)) {
				throw new McpAuthError(
					503,
					"mcp_not_configured",
					"MCP role reader is not configured",
				);
			}
			const origin = mcpZitadelApiOrigin(cfg)?.replace(/\/$/, "");
			const token = cfg.MCP_ROLE_READER_TOKEN;
			const projectId = cfg.MCP_HOMESTACKS_ROLE_PROJECT_ID;
			if (!origin || !token || !projectId) {
				throw new McpAuthError(
					503,
					"mcp_not_configured",
					"MCP role reader is not configured",
				);
			}

			let response: Response;
			try {
				response = await fetcher(
					`${origin}/management/v1/users/grants/_search`,
					{
						method: "POST",
						redirect: "error",
						cache: "no-store",
						signal: AbortSignal.timeout(10_000),
						headers: {
							Authorization: `Bearer ${token}`,
							"Content-Type": "application/json",
						},
						body: JSON.stringify({
							queries: [
								{ userIdQuery: { userId: sub } },
								{ projectIdQuery: { projectId } },
							],
						}),
					},
				);
			} catch {
				throw new McpAuthError(
					503,
					"identity_unavailable",
					"Identity grants are unavailable",
				);
			}

			if (!response.ok) {
				throw new McpAuthError(
					503,
					"identity_unavailable",
					"Identity grants are unavailable",
				);
			}

			const body = (await response.json()) as GrantSearchResult;
			const keys = new Set<string>();
			for (const grant of body.result ?? []) {
				if (grant.state !== "USER_GRANT_STATE_ACTIVE") {
					continue;
				}
				for (const key of grant.roleKeys ?? []) {
					if (key) {
						keys.add(key);
					}
				}
			}
			return [...keys];
		},
	};
}

let roleReader: McpRoleReader | undefined;

export function getMcpRoleReader(): McpRoleReader | undefined {
	if (!mcpRoleReaderConfigured()) {
		return undefined;
	}
	if (!roleReader) {
		roleReader = createHomestacksGrantRoleReader();
	}
	return roleReader;
}

export function setMcpRoleReader(next: McpRoleReader | undefined): void {
	roleReader = next;
}
