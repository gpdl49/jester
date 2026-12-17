import type { IntrospectionClaims } from "@/lib/mcp/auth/introspection";
import { mcpConfig } from "@/lib/mcp/config";

export function homestacksProjectRolesClaimKey(projectId: string): string {
	return `urn:zitadel:iam:org:project:${projectId}:roles`;
}

/**
 * Role keys from Zitadel's project roles map
 * (`{"jester": {"<orgId>": "<org domain>"}}`) only when the grant names
 * `orgId`. Other org keys are ignored.
 */
export function roleKeysFromHomestacksRolesClaim(
	value: unknown,
	orgId: string,
): string[] {
	if (!value || typeof value !== "object" || Array.isArray(value)) {
		return [];
	}
	return Object.entries(value as Record<string, unknown>)
		.filter(
			([key, orgs]) =>
				key !== "" &&
				orgs !== null &&
				typeof orgs === "object" &&
				!Array.isArray(orgs) &&
				Object.hasOwn(orgs as object, orgId),
		)
		.map(([key]) => key);
}

/** Role keys from Zitadel introspection (namespaced Homestacks claim only). */
export function roleKeysFromIntrospectionClaims(
	claims: IntrospectionClaims,
): string[] {
	const cfg = mcpConfig();
	if (cfg.MCP_VERIFIER_MODE === "test" && claims.groups?.length) {
		return claims.groups;
	}

	const projectId = cfg.MCP_HOMESTACKS_ROLE_PROJECT_ID;
	const orgId = cfg.MCP_HOMESTACKS_ROLE_ORG_ID;
	if (!projectId || !orgId) {
		return [];
	}

	const scoped = claims[homestacksProjectRolesClaimKey(projectId)];
	return roleKeysFromHomestacksRolesClaim(scoped, orgId);
}
