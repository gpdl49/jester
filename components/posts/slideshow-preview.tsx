"use client";

import { useEffect, useState } from "react";
import { Button } from "@/components/ui/button";
import type { PostDetailDto } from "@/lib/api/types";
import { requestSlideshow, useSlideshowStatus } from "@/lib/client/posts";

export function SlideshowPreview({ post }: { post: PostDetailDto }) {
	const [polling, setPolling] = useState(false);
	const [feedback, setFeedback] = useState("");
	const status = useSlideshowStatus(post.id, polling);
	const media = `/api/posts/${post.id}/slideshow`;
	const ready = status.data?.ready;

	useEffect(() => {
		if (!polling || ready) return;
		const timer = window.setTimeout(() => {
			setPolling(false);
			setFeedback(
				"The video is taking longer than expected. Check again or retry rendering.",
			);
		}, 420_000);
		return () => window.clearTimeout(timer);
	}, [polling, ready]);

	async function render() {
		setFeedback("");
		setPolling(true);
		try {
			await requestSlideshow(post.id);
			await status.refetch();
		} catch (error) {
			setFeedback(
				error instanceof Error ? error.message : "Couldn’t request a render",
			);
			setPolling(false);
		}
	}

	async function copyCaption() {
		try {
			await navigator.clipboard.writeText(post.renderedCaption);
			setFeedback("Caption copied.");
		} catch {
			setFeedback("Copy the caption from the preview below.");
		}
	}

	return (
		<section className="space-y-3 rounded-xl border border-line bg-surface p-4">
			<h2 className="font-semibold">Slideshow Reel</h2>
			<p className="text-sm text-muted">
				{post.slideshow?.secondsPerPanel} seconds per panel
			</p>
			{post.slideshow?.finishInInstagram && (
				<p className="text-sm">
					Download the video, create a Reel in Instagram, and choose music
					there. You can save it as an Instagram draft before publishing.
				</p>
			)}
			{ready ? (
				<>
					{/* The slideshow has no spoken audio. */}
					{/* biome-ignore lint/a11y/useMediaCaption: the slideshow contains no audio */}
					<video
						className="max-h-96 rounded-lg"
						src={media}
						preload="metadata"
						playsInline
						controls
					/>
					<div className="flex flex-wrap gap-2">
						<Button size="sm" variant="secondary" asChild>
							<a href={`${media}?download=1`}>Download MP4</a>
						</Button>
						<Button
							size="sm"
							variant="secondary"
							onClick={() => void copyCaption()}
						>
							Copy caption
						</Button>
					</div>
				</>
			) : (
				<Button
					size="sm"
					variant="secondary"
					disabled={polling}
					onClick={() => void render()}
				>
					{polling ? "Rendering…" : "Render video"}
				</Button>
			)}
			{feedback && (
				<p role="status" className="text-sm">
					{feedback}
				</p>
			)}
		</section>
	);
}
