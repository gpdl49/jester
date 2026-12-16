import { ensureUserRow } from "@/lib/auth";
import {
	type McpAppPolicy,
	McpAuthError,
	type VerifiedAccessToken,
} from "@/lib/mcp/auth/types";
import { mcpConfig } from "@/lib/mcp/config";

/** Same REQUIRED_GROUP / ADMIN_GROUP semantics as oauth2-proxy routes. */
export function createJesterAppPolicy(): McpAppPolicy {
	return {
		async authorize(identity: VerifiedAccessToken) {
			const cfg = mcpConfig();
			if (!identity.groups.includes(cfg.REQUIRED_GROUP)) {
				throw new McpAuthError(
					403,
					"forbidden",
					`Requires the ${cfg.REQUIRED_GROUP} role`,
				);
			}
			const id = await ensureUserRow({
				sub: identity.sub,
				email: null,
				username: null,
				groups: identity.groups,
			});
			return {
				sub: identity.sub,
				email: null,
				username: null,
				groups: identity.groups,
				id,
				isAdmin: identity.groups.includes(cfg.ADMIN_GROUP),
			};
		},
	};
}

let policy: McpAppPolicy | undefined;

export function getMcpAppPolicy(): McpAppPolicy {
	if (!policy) {
		policy = createJesterAppPolicy();
	}
	return policy;
}

export function setMcpAppPolicy(next: McpAppPolicy | undefined): void {
	policy = next;
}
