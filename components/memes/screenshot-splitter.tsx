"use client";

import Image from "next/image";
import { type PointerEvent, useEffect, useRef, useState } from "react";
import { Button } from "@/components/ui/button";
import { cn } from "@/components/ui/cn";
import {
	completeUpload,
	createUpload,
	uploadToPresignedUrl,
	waitForPanelImport,
} from "@/lib/client/media";
import {
	panelFilename,
	type SplitPanel,
	splitScreenshot,
	suggestSplitBoundary,
} from "@/lib/media/edit/split";
import {
	downloadScreenshotPanel,
	drawScreenshotPanel,
	exportScreenshotPanel,
	openScreenshot,
} from "@/lib/media/edit/split-browser";
import { MAX_HARD_SET_PANELS } from "@/lib/media/schema";

type Screenshot = Awaited<ReturnType<typeof openScreenshot>>;
type Source =
	| { status: "loading" | "error" }
	| { status: "ready"; screenshot: Screenshot };

export function ScreenshotSplitter({
	src,
	alt,
	onClose,
}: {
	src: string;
	alt: string;
	onClose: () => void;
}) {
	const [source, setSource] = useState<Source>({ status: "loading" });
	useEffect(() => {
		const controller = new AbortController();
		let screenshot: Screenshot | undefined;
		openScreenshot(src, controller.signal).then(
			(opened) => {
				if (controller.signal.aborted) {
					opened.close();
					return;
				}
				screenshot = opened;
				setSource({ status: "ready", screenshot: opened });
			},
			() => {
				if (!controller.signal.aborted) setSource({ status: "error" });
			},
		);
		return () => {
			controller.abort();
			screenshot?.close();
		};
	}, [src]);

	return (
		<section
			aria-label="Split screenshot"
			className="min-w-0 space-y-4 rounded-2xl border border-line bg-surface p-4"
		>
			<div className="flex flex-wrap items-center justify-between gap-2">
				<h2 className="font-semibold text-fg">Split screenshot</h2>
				<Button size="sm" onClick={onClose}>
					Close splitter
				</Button>
			</div>
			{source.status === "loading" && (
				<p role="status" className="text-sm text-muted">
					Loading original screenshot…
				</p>
			)}
			{source.status === "error" && (
				<p role="alert" className="text-sm text-danger">
					Couldn’t load the original screenshot. Use a still PNG, JPEG or WebP.
					Close and reopen the splitter to retry.
				</p>
			)}
			{source.status === "ready" && (
				<SplitControls screenshot={source.screenshot} alt={alt} />
			)}
		</section>
	);
}

function SplitControls({
	screenshot,
	alt,
}: {
	screenshot: Screenshot;
	alt: string;
}) {
	const { image, url } = screenshot;
	const { width, height } = image;
	const [cuts, setCuts] = useState<{ id: number; position: number }[]>(() =>
		height >= 2 ? [{ id: 0, position: Math.floor(height / 2) / height }] : [],
	);
	const nextId = useRef(1);
	const [selected, setSelected] = useState(0);
	const [zoom, setZoom] = useState<"width" | "whole" | "actual">("width");
	const [busyPanel, setBusyPanel] = useState<number | null>(null);
	const [saveId, setSaveId] = useState<string>();
	const [saveState, setSaveState] = useState<"saving" | "saved" | "error">();
	const [saveError, setSaveError] = useState("");
	const [downloadError, setDownloadError] = useState<string | null>(null);
	const viewport = useRef<HTMLDivElement>(null);
	const photo = useRef<HTMLDivElement>(null);
	const drag = useRef<{ pointer: number; startY: number; row: number } | null>(
		null,
	);
	const { boundaries, panels } = splitScreenshot(cuts, height);
	const selectedRow = boundaries[selected]?.row;
	const suggestedRow = suggestSplitBoundary(panels);

	function showRow(row: number) {
		const scroll = viewport.current;
		const frame = photo.current;
		if (!scroll || !frame) return;
		scroll.scrollTo({
			top:
				frame.offsetTop +
				(row / height) * frame.offsetHeight -
				scroll.clientHeight / 2,
		});
	}

	function selectCut(index: number, row: number) {
		setSelected(index);
		showRow(row);
	}

	function moveCut(index: number, requested: number, scrollToCut: boolean) {
		if (saveId) return;
		const min = (boundaries[index - 1]?.row ?? 0) + 1;
		const max = (boundaries[index + 1]?.row ?? height) - 1;
		const row = Math.min(max, Math.max(min, Math.round(requested)));
		setCuts((current) =>
			current.map((cut, i) =>
				i === index ? { ...cut, position: row / height } : cut,
			),
		);
		if (scrollToCut) showRow(row);
	}

	function addCut() {
		if (saveId) return;
		if (suggestedRow === null) return;
		const index = boundaries.filter(({ row }) => row < suggestedRow).length;
		setCuts([
			...cuts.slice(0, index),
			{ id: nextId.current++, position: suggestedRow / height },
			...cuts.slice(index),
		]);
		setSelected(index);
		showRow(suggestedRow);
	}

	function removeCut() {
		if (saveId) return;
		const index = Math.min(selected, boundaries.length - 2);
		const remaining = cuts.filter((_, i) => i !== selected);
		setSelected(Math.max(0, index));
		setCuts(remaining);
		const next = remaining[index];
		if (next) showRow(Math.round(next.position * height));
	}

	function startDrag(
		event: PointerEvent<HTMLButtonElement>,
		index: number,
		row: number,
	) {
		if (saveId) return;
		if (event.button !== 0) return;
		event.currentTarget.setPointerCapture(event.pointerId);
		drag.current = {
			pointer: event.pointerId,
			startY: event.clientY,
			row,
		};
		setSelected(index);
	}

	function dragCut(event: PointerEvent<HTMLButtonElement>, index: number) {
		const active = drag.current;
		const renderedHeight = photo.current?.getBoundingClientRect().height;
		if (active?.pointer !== event.pointerId || !renderedHeight) return;
		moveCut(
			index,
			active.row + ((event.clientY - active.startY) / renderedHeight) * height,
			false,
		);
	}

	async function saveSet() {
		const id = saveId ?? crypto.randomUUID();
		setSaveId(id);
		setSaveState("saving");
		try {
			const uploads: string[] = [];
			for (const [position, panel] of panels.entries()) {
				const blob = await exportScreenshotPanel(image, panel);
				const { upload, uploadUrl, uploadHeaders, hardSet } =
					await createUpload({
						contentType: blob.type,
						size: blob.size,
						hardSet: { id, position, count: panels.length },
					});
				if (
					hardSet?.id !== id ||
					hardSet.position !== position ||
					hardSet.count !== panels.length
				) {
					throw new Error(
						"This Jester server does not support grouped uploads yet.",
					);
				}
				if (upload.status === "pending" || upload.status === "failed") {
					await uploadToPresignedUrl(uploadUrl, uploadHeaders, blob);
				}
				if (upload.status !== "imported") {
					await completeUpload(upload.id);
					uploads.push(upload.id);
				}
			}
			await Promise.all(uploads.map(waitForPanelImport));
			setSaveState("saved");
		} catch (error) {
			setSaveError(
				error instanceof Error ? error.message : "Try again to resume saving",
			);
			setSaveState("error");
		}
	}

	async function download(index: number, panel: SplitPanel) {
		setBusyPanel(index);
		setDownloadError(null);
		try {
			const blob = await exportScreenshotPanel(image, panel);
			downloadScreenshotPanel(blob, panelFilename(index));
		} catch {
			setDownloadError(
				`Couldn’t export part ${index + 1}. Try adding a cut to make the panel smaller.`,
			);
		} finally {
			setBusyPanel(null);
		}
	}

	if (height < 2)
		return (
			<p className="text-sm text-muted">
				This screenshot needs at least two rows to split.
			</p>
		);

	return (
		<>
			<p className="text-sm text-muted">
				Drag a cut line or use the row slider to place it between captions or
				images. Downloads use the original pixels.
			</p>
			<div className="flex flex-wrap gap-2">
				<Button
					size="sm"
					variant={zoom === "width" ? "primary" : "secondary"}
					aria-pressed={zoom === "width"}
					onClick={() => setZoom("width")}
				>
					Read at full width
				</Button>
				<Button
					size="sm"
					variant={zoom === "whole" ? "primary" : "secondary"}
					aria-pressed={zoom === "whole"}
					onClick={() => setZoom("whole")}
				>
					Fit whole screenshot
				</Button>
				<Button
					size="sm"
					variant={zoom === "actual" ? "primary" : "secondary"}
					aria-pressed={zoom === "actual"}
					onClick={() => setZoom("actual")}
				>
					Actual pixels
				</Button>
				<Button size="sm" disabled={suggestedRow === null} onClick={addCut}>
					Add cut
				</Button>
			</div>
			<div
				ref={viewport}
				className="relative max-h-[55vh] overflow-auto rounded-lg border border-line bg-canvas"
			>
				<div
					ref={photo}
					className="relative mx-auto"
					style={{
						width: zoom === "actual" ? width : undefined,
						maxWidth:
							zoom === "whole"
								? `min(${width}px, ${(55 * width) / height}vh)`
								: width,
					}}
				>
					<Image
						src={url}
						alt={alt}
						width={width}
						height={height}
						unoptimized
						className="block h-auto w-full"
					/>
					{boundaries.map(({ id, row }, index) => (
						<div
							key={id}
							className="pointer-events-none absolute inset-x-0 border-t-2 border-dashed border-white drop-shadow-[0_0_1px_black]"
							style={{ top: `${(row / height) * 100}%` }}
						>
							<Button
								size="sm"
								variant={selected === index ? "primary" : "secondary"}
								aria-label={`Select or drag cut ${index + 1}`}
								aria-pressed={selected === index}
								className="pointer-events-auto absolute right-1 -translate-y-1/2 touch-none cursor-ns-resize"
								onClick={() => selectCut(index, row)}
								onPointerDown={(event) => startDrag(event, index, row)}
								onPointerMove={(event) => dragCut(event, index)}
								onLostPointerCapture={(event) => {
									if (drag.current?.pointer === event.pointerId)
										drag.current = null;
								}}
							>
								Cut {index + 1}
							</Button>
						</div>
					))}
				</div>
			</div>
			{selectedRow !== undefined && (
				<fieldset className="min-w-0 space-y-2 rounded-lg border border-line p-3">
					<legend className="px-1 text-sm font-medium">Cut controls</legend>
					<div className="flex flex-wrap gap-2">
						{boundaries.map(({ id, row }, index) => (
							<Button
								key={id}
								size="sm"
								variant={selected === index ? "primary" : "secondary"}
								aria-pressed={selected === index}
								onClick={() => selectCut(index, row)}
							>
								Cut {index + 1}
							</Button>
						))}
					</div>
					<label className="flex flex-col gap-1 text-sm">
						Cut {selected + 1} row
						<input
							type="range"
							min={(boundaries[selected - 1]?.row ?? 0) + 1}
							max={(boundaries[selected + 1]?.row ?? height) - 1}
							value={selectedRow}
							aria-valuetext={`Row ${selectedRow} of ${height}`}
							onChange={(event) =>
								moveCut(selected, event.currentTarget.valueAsNumber, true)
							}
						/>
					</label>
					<div className="flex flex-wrap items-center gap-2">
						<span className="text-sm text-muted">
							Row {selectedRow} of {height}
						</span>
						<Button
							size="sm"
							onClick={() => moveCut(selected, selectedRow - 1, true)}
						>
							Move up 1 row
						</Button>
						<Button
							size="sm"
							onClick={() => moveCut(selected, selectedRow + 1, true)}
						>
							Move down 1 row
						</Button>
						<Button size="sm" onClick={removeCut}>
							Remove cut {selected + 1}
						</Button>
					</div>
				</fieldset>
			)}
			{boundaries.length === 0 ? (
				<p className="text-sm text-muted">
					Add a cut to preview and download the parts.
				</p>
			) : (
				<div className="space-y-2">
					<h3 className="text-sm font-semibold">Parts ({panels.length})</h3>
					<Button
						size="sm"
						variant="primary"
						disabled={
							panels.length > MAX_HARD_SET_PANELS ||
							saveState === "saving" ||
							saveState === "saved"
						}
						onClick={() => void saveSet()}
					>
						{saveState === "error" ? "Retry saving set" : "Save as hard set"}
					</Button>
					{saveState === "saving" && <p role="status">Uploading panels…</p>}
					{saveState === "saved" && (
						<p role="status">
							The set will appear in the library when every panel has imported.
						</p>
					)}
					{saveState === "error" && <p role="alert">{saveError}</p>}
					{panels.length > MAX_HARD_SET_PANELS && (
						<p>A set can contain up to {MAX_HARD_SET_PANELS} panels.</p>
					)}
					{downloadError && (
						<p role="alert" className="text-sm text-danger">
							{downloadError}
						</p>
					)}
					<ol className="grid min-w-0 grid-cols-1 gap-3 sm:grid-cols-2">
						{panels.map((panel, index) => (
							<li
								key={boundaries[index - 1]?.id ?? "start"}
								className="min-w-0 space-y-2 rounded-lg border border-line bg-canvas p-2"
							>
								<PanelPreview image={image} panel={panel} index={index} />
								<p className="text-sm text-muted">
									Part {index + 1} · {width} × {panel.height} px
								</p>
								<Button
									size="sm"
									disabled={busyPanel !== null}
									onClick={() => void download(index, panel)}
								>
									{busyPanel === index
										? "Preparing PNG…"
										: `Download part ${index + 1}`}
								</Button>
							</li>
						))}
					</ol>
				</div>
			)}
		</>
	);
}

function PanelPreview({
	image,
	panel,
	index,
}: {
	image: ImageBitmap;
	panel: SplitPanel;
	index: number;
}) {
	const canvas = useRef<HTMLCanvasElement>(null);
	const [failed, setFailed] = useState(false);
	const { top, height } = panel;
	useEffect(() => {
		if (!canvas.current) return;
		try {
			drawScreenshotPanel(canvas.current, image, { top, height }, 960);
			setFailed(false);
		} catch {
			setFailed(true);
		}
	}, [image, top, height]);

	return (
		<>
			<canvas
				ref={canvas}
				role="img"
				aria-label={`Preview of part ${index + 1}`}
				className={cn(
					"mx-auto max-h-72 max-w-full object-contain",
					failed && "hidden",
				)}
			/>
			{failed && <p className="text-sm text-danger">Preview unavailable</p>}
		</>
	);
}
