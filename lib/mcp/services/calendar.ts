import type { SchedulePreviewDto } from "@/lib/api/types";
import { getSchedulePreview } from "@/lib/schedule/service";

export async function postingCalendarPreview(
	days = 14,
): Promise<SchedulePreviewDto> {
	const clamped = Math.min(Math.max(days, 1), 60);
	return getSchedulePreview(clamped);
}
