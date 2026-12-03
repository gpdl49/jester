import { z } from "zod";
import { defineJob } from "@/lib/jobs/define";
import { importFromUpload } from "@/lib/media/import";

// A separate queue prevents an older worker during the rollout from importing
// a grouped upload without assigning its hard-set membership.
export const importHardSetPanel = defineJob({
	name: "import.hard-set-panel",
	schema: z.object({ uploadId: z.uuid() }),
	queue: {
		policy: "stately",
		retryLimit: 3,
		retryDelay: 30,
		retryBackoff: true,
	},
	handler: async ({ uploadId }) => {
		await importFromUpload(uploadId);
	},
});
