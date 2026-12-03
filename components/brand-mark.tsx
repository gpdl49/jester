// Jester's mark, drawn inline from the same geometry as branding/icon.svg so
// the header matches the favicon, PWA icons and iOS AppIcon.
export const CAP_PATH =
	"M142 340 C134 262 104 204 62 206 C128 186 194 224 216 274 C218 204 232 146 278 102 C266 160 284 222 296 274 C318 224 384 186 450 206 C408 204 378 262 370 340 Z";

export const BRAND_COLORS = {
	ground: "#FFC233",
	left: "#D62839",
	right: "#2B1640",
} as const;

export function BrandMark({ className }: { className?: string }) {
	return (
		<svg
			viewBox="0 0 512 512"
			aria-hidden="true"
			focusable="false"
			className={className}
		>
			<defs>
				<clipPath id="jester-mark-left">
					<rect width="256" height="512" />
				</clipPath>
				<clipPath id="jester-mark-right">
					<rect x="256" width="256" height="512" />
				</clipPath>
			</defs>
			<rect width="512" height="512" rx="112" fill={BRAND_COLORS.ground} />
			<g transform="translate(0 22)">
				<path
					d={CAP_PATH}
					fill={BRAND_COLORS.left}
					clipPath="url(#jester-mark-left)"
				/>
				<path
					d={CAP_PATH}
					fill={BRAND_COLORS.right}
					clipPath="url(#jester-mark-right)"
				/>
				<rect
					x="124"
					y="326"
					width="264"
					height="64"
					rx="22"
					fill={BRAND_COLORS.right}
				/>
				<circle cx="66" cy="230" r="30" fill={BRAND_COLORS.right} />
				<circle cx="284" cy="100" r="30" fill={BRAND_COLORS.right} />
				<circle cx="446" cy="230" r="30" fill={BRAND_COLORS.right} />
			</g>
		</svg>
	);
}
