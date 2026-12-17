import type { IntrospectionClaims } from "@/lib/mcp/auth/introspection";
import { mcpConfig } from "@/lib/mcp/config";

export function homestacksProjectRolesClaimKey(projectId: string): string {
	return `urn:zitadel:iam:org:project:${projectId}:roles`;
}

/** Role keys from Zitadel introspection (project-scoped), not Management grant search. */
export function roleKeysFromIntrospectionClaims(
	claims: IntrospectionClaims,
): string[] {
	if (claims.groups?.length) {
		return claims.groups;
	}

	const cfg = mcpConfig();
	const homestacksProjectId = cfg.MCP_HOMESTACKS_ROLE_PROJECT_ID;
	if (homestacksProjectId) {
		const scoped = claims[homestacksProjectRolesClaimKey(homestacksProjectId)];
		if (scoped && typeof scoped === "object") {
			return Object.keys(scoped);
		}
	}

	const generic = claims["urn:zitadel:iam:org:project:roles"];
	if (generic && typeof generic === "object") {
		return Object.keys(generic);
	}

	return [];
}
