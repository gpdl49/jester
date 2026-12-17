import { ensureUserRow } from "@/lib/auth";
import {
	createHomestacksGrantRoleReader,
	getMcpRoleReader,
	type McpRoleReader,
} from "@/lib/mcp/auth/roles";
import {
	type McpAppPolicy,
	McpAuthError,
	type VerifiedAccessToken,
} from "@/lib/mcp/auth/types";
import { mcpConfig, mcpRoleReaderConfigured } from "@/lib/mcp/config";

async function resolveRoleKeys(
	identity: VerifiedAccessToken,
	reader: McpRoleReader | undefined,
): Promise<string[]> {
	if (reader) {
		return reader.roleKeysForSub(identity.sub);
	}
	if (mcpRoleReaderConfigured()) {
		return createHomestacksGrantRoleReader().roleKeysForSub(identity.sub);
	}
	return identity.groups;
}

/** Same REQUIRED_GROUP / ADMIN_GROUP semantics as oauth2-proxy routes. */
export function createJesterAppPolicy(reader?: McpRoleReader): McpAppPolicy {
	return {
		async authorize(identity: VerifiedAccessToken) {
			const cfg = mcpConfig();
			const groups = await resolveRoleKeys(
				identity,
				reader ?? getMcpRoleReader(),
			);

			if (
				cfg.MCP_VERIFIER_MODE === "zitadel" &&
				!mcpRoleReaderConfigured() &&
				groups.length === 0
			) {
				throw new McpAuthError(
					403,
					"forbidden",
					"No application roles on access token introspection",
				);
			}
			if (!groups.includes(cfg.REQUIRED_GROUP)) {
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
				groups,
			});
			return {
				sub: identity.sub,
				email: null,
				username: null,
				groups,
				id,
				isAdmin: groups.includes(cfg.ADMIN_GROUP),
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
