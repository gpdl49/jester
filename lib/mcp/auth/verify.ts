import {
	type AccessTokenIntrospector,
	createIntrospectionVerifier,
	type JwtClaims,
	jwtClaimsToIntrospection,
	testTokenIntrospection,
} from "@/lib/mcp/auth/introspection";
import type { AccessTokenVerifier } from "@/lib/mcp/auth/types";

export type { JwtClaims } from "@/lib/mcp/auth/introspection";

/** Wraps a parseClaims helper for unit tests (simulates introspection JSON). */
export function createConfiguredVerifier(
	parseClaims: (token: string) => JwtClaims | null,
): AccessTokenVerifier {
	const introspector: AccessTokenIntrospector = {
		async introspect(token) {
			return (
				testTokenIntrospection(token) ??
				jwtClaimsToIntrospection(parseClaims(token) ?? {})
			);
		},
	};
	return createIntrospectionVerifier(introspector);
}

export { testTokenIntrospection as testBearerClaims } from "@/lib/mcp/auth/introspection";

let verifier: AccessTokenVerifier | undefined;

export function getAccessTokenVerifier(): AccessTokenVerifier {
	if (!verifier) {
		verifier = createIntrospectionVerifier({
			async introspect(token) {
				return testTokenIntrospection(token);
			},
		});
	}
	return verifier;
}

export function setAccessTokenVerifier(
	next: AccessTokenVerifier | undefined,
): void {
	verifier = next;
}

export {
	createIntrospectionVerifier,
	validateIntrospection,
} from "@/lib/mcp/auth/introspection";
