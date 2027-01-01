// Strata server gate — the "start it for me" flow for local Strata models.
//
// Strata serves local models behind an OpenAI-compatible API, but its server
// only runs on demand (the engine holds the GPU's expert cache while it
// does). When a prompt is typed against a strata model and the server is
// down, this offers to start it (the polkit-raising shim, then the startup
// journal streamed into a widget until /health answers), then delivers the
// original prompt via pi.sendUserMessage(). The offer only appears where
// strata.service exists; elsewhere the prompt passes through untouched.
//
// /unload and /load drive the same lazy-load machinery by hand; a
// keep-awake beacon re-stamps the server's idle baseline while pi is open.

import { spawn } from "node:child_process";
import { readFileSync, watch } from "node:fs";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { agentDir, agentPath } from "./lib/agent-dir.ts";
import {
	STRATA_UNIT,
	ensureStrataTelemetry,
	isStrataModel,
	strataEffectiveEngineState,
	strataEngineState,
	strataLive,
	strataManualLoadSet,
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

// ── manual load / unload ─────────────────────────────────────
//
// POST /unload stops the engine between requests ("busy" → 409 while a
// request runs or queues); POST /load starts it now and stamps
// last_request_at, so the server's idle-unload timer restarts from that
// moment. Both guard against form posts: application/json, no body of note.

async function postControl(root: string, path: string): Promise<Response> {
	return fetch(`${root}${path}`, {
		method: "POST",
		headers: { "Content-Type": "application/json" },
		body: "{}",
	});
}

// ── keep-awake beacon ───────────────────────────────────────
//
// While the strata model is current and the beacon is armed, POST /load
// re-stamps the server's idle baseline (free on a loaded model), so the idle
// timer never fires while pi is open. An UNLOADED model is left alone — pi
// being open must not fill the GPU on its own.

const KEEPALIVE_MS = 60_000;
const KEEP_AWAKE_WINDOW = 2 * KEEPALIVE_MS; // a snapshot older than two intervals cannot be trusted

function keepAwakeArmed(): boolean {
	return gt.__piStrataKeepAwake !== false;
}

function keepAwakeTick(): void {
	if (!keepAwakeArmed()) return;
	const ctx = gt.__piStrataCtx as any;
	if (!hasUI(ctx)) return;
	const model = ctx.model as StrataModelLike | undefined;
	if (!isStrataModel(model)) return;
	const root = strataRoot(model);
	if (!root) return;
	// A FORCED fresh read: the cached snapshot may be up to TELEMETRY_TTL_MS
	// stale, and acting on "loaded" after a manual /unload landed in between
	// would cold-load the model the user just freed.
	ensureStrataTelemetry(
		root,
		() => {
			if (!keepAwakeArmed()) return;
			const t = strataTelemetry();
			if (!t || t.root !== root || !t.data || Date.now() - t.at > KEEP_AWAKE_WINDOW) return;
			const state = strataEngineState(t.data, t.live);
			if (state === null || state === "unloaded") return; // lazy: leave it asleep
			void postControl(root, "/load").catch(() => {
				// the server went away; the next tick tries again
			});
		},
		true,
	);
}

function ensureKeepAwake(): void {
	if (gt.__piStrataKeepAwakeTimer) return;
	const timer = setInterval(() => keepAwakeTick(), KEEPALIVE_MS);
	(timer as any).unref?.();
	gt.__piStrataKeepAwakeTimer = timer;
}

// The strata model the command should act on, or null with a notice already
// shown. The commands are registered everywhere, so non-strata sessions get
// a plain refusal instead of a mystery no-op.
function commandRoot(ctx: any, command: string): string | null {
	const model = ctx.model as StrataModelLike | undefined;
	if (!isStrataModel(model)) {
		ctx.ui.notify(`${command}: the current model is not a strata model`, "warning");
		return null;
	}
	const root = strataRoot(model);
	if (!root) {
		ctx.ui.notify(`${command}: the strata model has no server URL`, "warning");
		return null;
	}
	return root;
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
// While the statusline's state reads STARTING (a minute or two of load),
// this streams the unit journal into a widget above the editor and retires
// it once the load settles. `-n 0`: only lines from THIS load onward.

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

// ── live model switch ───────────────────────────────────────
//
// A host-side model switch (modelConfigs' `active`, then ldp) repoints
// ~/.pi/agent/models.json and settings.json at new store paths (home-manager
// symlinks). pi reads models.json once at session start, so a running session
// would otherwise keep the old model until /reload. This watches the agent
// dir for those swaps and, when the strata model changed, re-registers the
// provider with the new definition (a runtime registerProvider takes effect
// immediately) and moves the session onto the new default — no /reload, no
// restart.

const MODEL_WATCH_DEBOUNCE_MS = 400;
let modelWatchTimer: ReturnType<typeof setTimeout> | null = null;

interface StrataModelConfig {
	provider: any;
	targetId: string;
	signature: string;
}

function readModelConfig(): StrataModelConfig | null {
	let models: any;
	let settings: any;
	try {
		models = JSON.parse(readFileSync(agentPath("models.json"), "utf8"));
		settings = JSON.parse(readFileSync(agentPath("settings.json"), "utf8"));
	} catch {
		return null; // mid-swap or unreadable: the next change re-triggers
	}
	const provider = models?.providers?.strata;
	const targetId = settings?.defaultModel;
	if (!provider || !Array.isArray(provider.models) || typeof targetId !== "string") return null;
	return { provider, targetId, signature: JSON.stringify({ provider, defaultModel: targetId }) };
}

function applyModelSwitch(): void {
	const pi = gt.__piStrataPi as ExtensionAPI | undefined;
	const ctx = gt.__piStrataCtx as any;
	if (!pi || !hasUI(ctx)) return;
	const config = readModelConfig();
	if (!config) return;
	const current = ctx.model as StrataModelLike | undefined;
	// Only move a strata session; one the user pointed elsewhere stays put.
	if (!current || !isStrataModel(current)) return;
	if (gt.__piStrataModelSignature === config.signature) return;
	// Put the new definition in the registry, then move the session onto it.
	// This also covers metadata-only changes such as a context-window cap.
	pi.registerProvider("strata", config.provider);
	const model = ctx.modelRegistry.find("strata", config.targetId);
	if (!model) return;
	gt.__piStrataModelSignature = config.signature;
	const thinkingLevel = pi.getThinkingLevel();
	void pi.setModel(model).then((ok) => {
		if (!ok) return;
		if (current.id === config.targetId) {
			// A metadata refresh is not a model switch: keep the chosen effort.
			pi.setThinkingLevel(thinkingLevel);
			ctx.ui.notify(`strata: refreshed ${config.targetId} configuration`, "info");
		} else {
			ctx.ui.notify(`strata: switched model to ${config.targetId}`, "info");
		}
	});
}

function ensureModelWatch(): void {
	if (gt.__piStrataModelWatch) return;
	gt.__piStrataModelWatch = true;
	const initial = readModelConfig();
	if (initial) gt.__piStrataModelSignature = initial.signature;
	try {
		// Watch the directory, not the files: ldp swaps the symlinks, so the
		// inodes a per-file watch held change underneath it.
		watch(agentDir(), { persistent: false }, (_event, file) => {
			if (file !== "models.json" && file !== "settings.json") return;
			if (modelWatchTimer) clearTimeout(modelWatchTimer);
			modelWatchTimer = setTimeout(applyModelSwitch, MODEL_WATCH_DEBOUNCE_MS);
			(modelWatchTimer as any).unref?.();
		});
	} catch {
		gt.__piStrataModelWatch = false; // no agent dir here; /reload still works
	}
}

export default function strataExtension(pi: ExtensionAPI) {
	// The model watcher and the keep-awake beacon read pi/ctx off globalThis:
	// they outlive a single session, and a /reload replaces the runtime.
	gt.__piStrataPi = pi;
	// Keep the watcher's captured ctx fresh across /reload and session
	// replacement — the stale one throws on any member access (see hasUI()).
	pi.on("session_start", (_event, ctx) => {
		gt.__piStrataCtx = ctx;
		ensureKeepAwake();
		ensureModelWatch();
	});

	// /model changes carry a fresh ctx (the captured one goes stale on any
	// session replacement): keep the beacon's source of truth current.
	pi.on("model_select", (_event, ctx) => {
		gt.__piStrataCtx = ctx;
		ensureKeepAwake();
	});

	pi.registerCommand("unload", {
		description: "Unload the strata model from the GPU now (the next request loads it again)",
		handler: async (_args, ctx) => {
			const root = commandRoot(ctx, "/unload");
			if (!root) return;
			// Disarm BEFORE the POST: a beacon tick landing after the unload
			// would otherwise touch the model straight back to loaded.
			gt.__piStrataKeepAwake = false;
			let res: Response;
			try {
				res = await postControl(root, "/unload");
			} catch {
				ctx.ui.notify("strata: the server is not reachable", "error");
				return;
			}
			if (res.status === 409) {
				gt.__piStrataKeepAwake = true; // still loaded: re-arm
				ctx.ui.notify("strata: a request is running or queued — the model stays loaded", "warning");
				return;
			}
			if (!res.ok) {
				gt.__piStrataKeepAwake = true; // nothing was unloaded: re-arm
				ctx.ui.notify(`strata unload failed (HTTP ${res.status})`, "error");
				return;
			}
			const status = ((await res.json().catch(() => null)) as { status?: string } | null)?.status;
			if (status === "unloaded") ctx.ui.notify("strata: model unloaded (keep-awake off until /load)", "info");
			else if (status === "not loaded") ctx.ui.notify("strata: the model was already unloaded", "info");
			else {
				gt.__piStrataKeepAwake = true; // unexpected status: re-arm
				ctx.ui.notify(`strata unload: ${status ?? "unknown status"}`, "warning");
			}
		},
	});

	pi.registerCommand("load", {
		description: "Load the strata model now; the idle-unload timer starts from this moment",
		handler: async (_args, ctx) => {
			const root = commandRoot(ctx, "/load");
			if (!root) return;
			if (!hasUI(ctx)) return;
			// Track the session for the lazy-load journal watcher, and assert
			// the load while it runs: the engine reads "unloaded" on the wire
			// during a manual load (the loading thread holds the fifo), so
			// without the flag the chip and the progress widget stay blind.
			gt.__piStrataRoot = root;
			gt.__piStrataCtx = ctx;
			strataManualLoadSet(true);
			gt.__piStrataKeepAwake = true; // a manual load asks to stay loaded
			ensureLoadWatcher();
			// The load takes minutes and the POST only answers when it
			// finishes — run it detached, like the start flow, and let the
			// journal widget carry the progress meanwhile.
			void (async () => {
				try {
					const res = await postControl(root, "/load");
					if (!hasUI(ctx)) return;
					if (res.ok) {
						ctx.ui.notify("strata: model loaded — kept awake while pi runs", "info");
					} else if (res.status === 503) {
						const body = (await res.json().catch(() => null)) as { error?: { message?: string } } | null;
						ctx.ui.notify(`strata: load failed — ${body?.error?.message ?? "the server refused"}`, "error");
					} else {
						ctx.ui.notify(`strata load failed (HTTP ${res.status})`, "error");
					}
				} catch {
					if (hasUI(ctx)) ctx.ui.notify("strata: the server is not reachable", "error");
				} finally {
					strataManualLoadSet(false);
				}
			})();
		},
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
