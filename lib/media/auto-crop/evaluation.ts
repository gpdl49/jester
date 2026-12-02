import type { AutoCropResult, NormalizedCrop } from "./index";

export interface LabeledRegion {
	label: string;
	rect: NormalizedCrop;
}

export type ExpectedCrop =
	| {
			kind: "suggestion";
			crop: NormalizedCrop;
			retain: readonly LabeledRegion[];
			remove: readonly LabeledRegion[];
	  }
	| {
			kind: "abstention";
			reason: "already-cropped" | "no-clear-crop" | "low-confidence";
			retain?: readonly LabeledRegion[];
	  };

function area(rect: NormalizedCrop): number {
	return rect.width * rect.height;
}

function intersection(a: NormalizedCrop, b: NormalizedCrop): number {
	const width = Math.min(a.x + a.width, b.x + b.width) - Math.max(a.x, b.x);
	const height = Math.min(a.y + a.height, b.y + b.height) - Math.max(a.y, b.y);
	return Math.max(0, width) * Math.max(0, height);
}

function retainedFraction(crop: NormalizedCrop, rect: NormalizedCrop): number {
	return Math.min(1, intersection(crop, rect) / area(rect));
}

function scoreRegions(crop: NormalizedCrop, regions: readonly LabeledRegion[]) {
	return regions.map(({ label, rect }) => ({
		label,
		fraction: retainedFraction(crop, rect),
	}));
}

export function scoreAutoCrop(expected: ExpectedCrop, result: AutoCropResult) {
	if (result.kind === "abstention" && result.reason === "invalid-output") {
		return { outcome: "invalid-output" } as const;
	}
	if (expected.kind === "abstention") {
		return result.kind === "abstention"
			? ({
					outcome: "abstained",
					reasonMatches: expected.reason === result.reason,
				} as const)
			: ({
					outcome: "unexpected-suggestion",
					retention: scoreRegions(result.crop, expected.retain ?? []),
				} as const);
	}
	if (result.kind === "abstention") {
		return { outcome: "missed-suggestion", reason: result.reason } as const;
	}

	const overlap = intersection(expected.crop, result.crop);
	return {
		outcome: "suggested",
		iou: overlap / (area(expected.crop) + area(result.crop) - overlap),
		retention: scoreRegions(result.crop, expected.retain),
		chromeRemaining: scoreRegions(result.crop, expected.remove),
	} as const;
}
