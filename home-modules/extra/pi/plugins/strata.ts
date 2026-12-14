// Strata server gate — the "start it for me" flow for local Strata models.
//
// Strata serves local models behind an OpenAI-compatible API, but its server
// only runs on demand (the engine holds the GPU's expert cache while it
// does). When a prompt is typed against a strata model and the server is
// down, this extension offers to start it: `sudo systemctl start strata`
// (the sudo shim raises the polkit prompt the operator approves), then the
// startup journal streams into a widget above the editor until the server
// answers /health — model loading takes minutes — and the original prompt is
// delivered afterwards via pi.sendUserMessage().
//
// The offer only appears when the machine pi runs on actually has the
// strata.service unit; elsewhere the prompt passes through untouched. The
// statusline's strata telemetry line lives in statusline.ts + lib/strata.ts.

import { spawn } from "node:child_process";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import {
	STRATA_UNIT,
	ensureStrataTelemetry,
	isStrataModel,
	strataEffectiveEngineState,
	strataLive,
	strataReachableCached,
	strataRoot,
	strataTelemetry,
	strataUnitAvailable,
	strataUnitState,
	type StrataModelLike,
} from "./lib/strata.ts";

const HEALTH_POLL_MS = 2_000;
const START_TIMEOUT_MS = 20 * 60_000; // the engine load is minutes, not seconds
const WIDGET_LINES = 12;

const gt = globalThis as Record<string, unknown>;

interface StartFlow {
	root: string;
	journal: ReturnType<typeof spawn> | null;
	timer: ReturnType<typeof setInterval> | null;
	done: boolean;
}

function activeFlow(): StartFlow | null {
	return (gt.__piStrataStart as StartFlow | undefined) ?? null;
}

function setActiveFlow(flow: StartFlow | null): void {
	gt.__piStrataStart = flow ?? undefined;
}

async function waitForServer(flow: StartFlow, onReady: () => void, onFail: (why: string) => void): Promise<void> {
	const started = Date.now();
	const poll = async () => {
		if (flow.done) return;
		if (await strataReachableCached(flow.root)) {
			finish(flow);
			onReady();
			return;
		}
		const state = strataUnitState();
		if (state === "failed") {
			finish(flow);
			onFail("the strata unit failed to start (check: journalctl -u strata)");
			return;
		}
		if (Date.now() - started > START_TIMEOUT_MS) {
			finish(flow);
			onFail(`the strata server did not come up within ${Math.round(START_TIMEOUT_MS / 60_000)} min`);
		}
	};
	flow.timer = setInterval(() => void poll(), HEALTH_POLL_MS);
	flow.timer.unref?.();
	void poll();
}

function finish(flow: StartFlow): void {
	flow.done = true;
	if (flow.timer) clearInterval(flow.timer);
	flow.journal?.kill();
	setActiveFlow(null);
}

// One start attempt + progress widget + prompt delivery. The journal tail is
// the "startup progress" on screen: journalctl is world-readable for the
// wheel group, so no elevation is needed to watch the load.
async function startStrata(
	pi: ExtensionAPI,
	ctx: any,
	root: string,
	deliver: () => void,
): Promise<void> {
	if (activeFlow()) {
		ctx.ui.notify("A strata start is already in flight", "warning");
		return;
	}
	const flow: StartFlow = { root, journal: null, timer: null, done: false };
	setActiveFlow(flow);

	const showLines = (lines: string[]) => {
		try {
			ctx.ui.setWidget(
				"strata-start",
				lines.map((l) => truncate(l)),
			);
		} catch {
			// the session was replaced mid-start (stale ctx): no UI left to draw
			finish(flow);
		}
	};
	showLines(["strata: starting (sudo may ask for your password)…"]);

	// Kick the unit. sudo runs outside the TUI's stdio: the polkit prompt
	// belongs to the operator's desktop agent, not to this process.
	try {
		spawn("sudo", ["systemctl", "start", STRATA_UNIT], {
			detached: true,
			stdio: "ignore",
		}).unref();
	} catch {
		finish(flow);
		ctx.ui.notify("Could not run: sudo systemctl start " + STRATA_UNIT, "error");
		return;
	}

	// Stream the unit journal into the widget until the server answers.
	// -n 0 (not -n <tail>): only lines written from THIS start attempt onward —
	// the previous attempt's logs must not leak into the new widget.
	try {
		const journal = spawn(
			"journalctl",
			["-u", STRATA_UNIT, "-f", "-n", "0", "-o", "cat", "--no-pager"],
			{ stdio: ["ignore", "pipe", "ignore"] },
		);
		flow.journal = journal;
		let buf = "";
		let lines: string[] = [];
		journal.stdout.on("data", (chunk: Buffer) => {
			if (flow.done) return;
			buf += chunk.toString();
			let nl: number;
			while ((nl = buf.indexOf("\n")) !== -1) {
				const line = buf.slice(0, nl);
				buf = buf.slice(nl + 1);
				if (line.trim() === "") continue;
				lines.push(line);
				if (lines.length > WIDGET_LINES) lines = lines.slice(lines.length - WIDGET_LINES);
				showLines(lines);
			}
		});
		journal.on("error", () => {
			// journal unreadable here — the widget just keeps the start line
		});
	} catch {
		// no journal streaming; health polling still drives the flow
	}

	await waitForServer(
		flow,
		() => {
			try {
				ctx.ui.setWidget("strata-start", undefined);
				ctx.ui.notify("strata server is up", "info");
				deliver();
			} catch {
				// the session was replaced while the server was starting: the
				// prompt has nothing left to be delivered to
			}
		},
		(why) => {
			try {
				ctx.ui.setWidget("strata-start", undefined);
				ctx.ui.notify(`strata start abandoned: ${why}`, "error");
			} catch {
				// the session is gone; nothing left to tell
			}
		},
	);
}

function truncate(line: string): string {
	return line.length > 200 ? line.slice(0, 197) + "…" : line;
}

// A ctx captured across a session replacement or reload is STALE and throws
// on any member access — including the hasUI probe — which inside a timer
// callback takes the whole process down (uncaughtException). Probe through
// this instead: stale → false, and callers treat it as "no live session".
function hasUI(ctx: any): boolean {
	try {
		return !!ctx?.hasUI;
	} catch {
		return false;
	}
}

// ── lazy-load journal watch ─────────────────────────────────
//
// With lazyLoad + idle-unload the server runs while the model does not: a
// prompt flips the engine into STARTING (a minute or two of load), then the
// model is resident again. When the statusline's state reads STARTING, this
// watcher streams the unit journal into a widget above the editor — the same
// view the manual start flow uses — and retires it once the load settles.
// -n 0 again: only lines from THIS load onward, never a previous attempt's.

const LOAD_CHECK_MS = 3_000;
const LOAD_WIDGET = "strata-load";
const LOAD_WIDGET_LINES = 12;

interface LoadWatch {
	root: string;
	ctx: any;
	journal: ReturnType<typeof spawn> | null;
	lines: string[];
}

function loadWatch(): LoadWatch | null {
	return (gt.__piStrataLoad as LoadWatch | undefined) ?? null;
}

function setLoadWatch(w: LoadWatch | null): void {
	gt.__piStrataLoad = w ?? undefined;
}

function stopLoadWatch(): void {
	const w = loadWatch();
	if (!w) return;
	w.journal?.kill();
	try {
		w.ctx?.ui?.setWidget(LOAD_WIDGET, undefined);
	} catch {
		// the session went away; nothing to clean up
	}
	setLoadWatch(null);
}

function startLoadWatch(root: string, ctx: any): void {
	const w: LoadWatch = { root, ctx, journal: null, lines: [] };
	setLoadWatch(w);
	const show = () => {
		try {
			w.ctx?.ui?.setWidget(LOAD_WIDGET, w.lines.map((l) => truncate(l)));
		} catch {
			stopLoadWatch();
		}
	};
	try {
		const journal = spawn("journalctl", ["-u", STRATA_UNIT, "-f", "-n", "0", "-o", "cat", "--no-pager"], {
			stdio: ["ignore", "pipe", "ignore"],
		});
		w.journal = journal;
		let buf = "";
		journal.stdout!.on("data", (chunk: Buffer) => {
			if (loadWatch() !== w) return;
			buf += chunk.toString();
			let nl: number;
			while ((nl = buf.indexOf("\n")) !== -1) {
				const line = buf.slice(0, nl);
				buf = buf.slice(nl + 1);
				if (line.trim() === "") continue;
				w.lines.push(line);
				if (w.lines.length > LOAD_WIDGET_LINES) w.lines = w.lines.slice(w.lines.length - LOAD_WIDGET_LINES);
				show();
			}
		});
		journal.on("error", () => {
			// journal unreadable here — the statusline chip still tracks the state
		});
	} catch {
		// no journal streaming; the chip alone still tells the story
	}
}

// One global watcher (globalThis: /reload keeps it, and every extension
// instance shares the state). It piggybacks the statusline's telemetry cache
// — ensureStrataTelemetry skips a fresh cache, so the fetch rate is bounded
// by the TTL either way — and only acts while the strata model is current.
function ensureLoadWatcher(): void {
	if (gt.__piStrataLoadWatcher) return;
	gt.__piStrataLoadWatcher = true;
	const timer = setInterval(() => {
		const root = gt.__piStrataRoot as string | undefined;
		const ctx = gt.__piStrataCtx as any;
		if (!root || !hasUI(ctx) || activeFlow()) return;
		ensureStrataTelemetry(root, () => {});
		const t = strataTelemetry();
		if (!t || t.root !== root || !t.data) {
			stopLoadWatch();
			return;
		}
		const state = strataEffectiveEngineState(t.data, strataLive());
		const w = loadWatch();
		if (state === "starting") {
			if (!w) startLoadWatch(root, ctx);
		} else if (w) {
			stopLoadWatch();
		}
	}, LOAD_CHECK_MS);
	(timer as any).unref?.();
}

export default function strataExtension(pi: ExtensionAPI) {
	// Keep the watcher's captured ctx fresh across /reload and session
	// replacement — the stale one throws on any member access (see hasUI()).
	pi.on("session_start", (_event, ctx) => {
		gt.__piStrataCtx = ctx;
	});

	pi.on("input", async (event: any, ctx: any) => {
		// Never re-gate the prompt we deliver ourselves after a start.
		if (event.source === "extension") return { action: "continue" };
		// Mid-run steering/queued messages presume a live run; leave them be.
		if (event.streamingBehavior != null) return { action: "continue" };

		const model = ctx.model as StrataModelLike | undefined;
		if (!isStrataModel(model)) return { action: "continue" };
		const root = strataRoot(model);
		if (!root) return { action: "continue" };

		// Track the current strata session for the lazy-load journal watcher.
		gt.__piStrataRoot = root;
		gt.__piStrataCtx = ctx;
		ensureLoadWatcher();

		if (await strataReachableCached(root)) return { action: "continue" };

		// Only offer the start on machines that can actually run the unit.
		if (!strataUnitAvailable()) return { action: "continue" };
		if (activeFlow()) return { action: "continue" };

		// A reload landing during the await above can leave ctx stale; the
		// safe probe degrades to "pass the prompt through" instead of crashing.
		if (!hasUI(ctx)) return { action: "continue" };
		const start = await ctx.ui.confirm(
			"Strata server is not running",
			"Start the strata server? (the model takes a few minutes to load)",
		);
		if (!start) return { action: "continue" };

		const text = event.text as string;
		const images = event.images as any[] | undefined;
		void startStrata(pi, ctx, root, () => {
			if (images && images.length > 0) {
				pi.sendUserMessage([{ type: "text", text }, ...images]);
			} else {
				pi.sendUserMessage(text);
			}
		});
		// The prompt is held by this extension and delivered once the server
		// is up; let pi skip its own (failing) dispatch.
		return { action: "handled" };
	});
}
