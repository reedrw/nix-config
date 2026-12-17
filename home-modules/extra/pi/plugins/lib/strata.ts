// Shared Strata plumbing for strata.ts (the start-when-down gate) and the
// statusline (the telemetry line). Strata serves local models behind an
// OpenAI-compatible API; the server exposes the exact JSON `strata monitor
// --json` prints at GET {root}/v1/telemetry, so neither consumer needs the
// strata CLI at runtime.
//
// This lib is instantiated once per importing extension entry, so ALL
// cross-extension state lives on globalThis ("__piStrata*" keys): the
// telemetry cache, the unit-availability cache, and the up-probe memo.
// /reload keeps globalThis, so state survives reloads.

import { execFileSync } from "node:child_process";

export interface StrataModelLike {
	provider?: string;
	baseUrl?: string;
	id?: string;
	name?: string;
}

const TELEMETRY_TTL_MS = 2_000;
const HEALTH_TIMEOUT_MS = 1_500;
const UNIT_CACHE_TTL_MS = 300_000;

export const STRATA_UNIT = "strata.service";

const gt_ = globalThis as Record<string, unknown>;

export function isStrataModel(model: StrataModelLike | undefined): boolean {
	return model?.provider === "strata";
}

// Server root: the provider's baseUrl with the /v1 API path stripped.
export function strataRoot(model: StrataModelLike | undefined): string | null {
	const base = model?.baseUrl;
	if (typeof base !== "string" || base === "") return null;
	return base.replace(/\/v1\/?$/, "");
}

// ── telemetry cache ─────────────────────────────────────────
//
// One cache entry (root + last snapshot + loading flag), refreshed at most
// every TELEMETRY_TTL_MS. onDone fires after a load settles so callers can
// repaint; a fresh-cache hit skips the fetch AND the callback.
//
// TWO endpoints feed the cache, because neither alone tells the whole story:
// /v1/telemetry carries the server state, RAM/VRAM and recent requests, but
// its per-request rows only fill in prompt_read on batch-slot engines — on a
// single-slot server they stay "admitted" for the whole prefill. /metrics's
// `live` view is what updates prompt_read/prompt_total in real time, so the
// prefill meter reads from there. The metrics fetch failing (old server,
// transient) must not lose the telemetry half.

export interface StrataTelemetry {
	root: string;
	at: number;
	data: any | null;
	live: any | null;
	error: string | null;
	loading: boolean;
}

function telemetryCache(): StrataTelemetry | null {
	return (gt_.__piStrataTelemetry as StrataTelemetry | undefined) ?? null;
}

export function strataTelemetry(): StrataTelemetry | null {
	return telemetryCache();
}

export function strataLive(): any | null {
	return telemetryCache()?.live ?? null;
}

// Snap the cached live view to idle when pi knows the engine is idle without
// waiting for a poll: at run settle (or when a tool takes over) the run's
// request is complete server-side and the engine stays idle until the next
// one, so the chip can flip to IDLE on this very render instead of lingering
// on GENERATING until the next poll catches up. The next poll overwrites the
// snap with the authoritative value.
export function strataSnapIdle(): void {
	const c = telemetryCache();
	if (c?.live) c.live = { ...c.live, state: "idle", queued: 0 };
}

// The mirror of strataSnapIdle for the moment the next request is known to
// be on its way (a tool finished; its result goes back to the model right
// after): snap the chip to READING immediately, bar and all. The bar is
// faked at 0% against the last request's prompt totals — the next prompt is
// about that size — until the poll brings the real numbers.
export function strataSnapReading(): void {
	const c = telemetryCache();
	if (!c?.live) return;
	const live = c.live;
	const total =
		typeof live.prompt_total === "number" && live.prompt_total > 0
			? live.prompt_total
			: typeof live.prompt_tokens === "number"
				? live.prompt_tokens
				: null;
	c.live = { ...live, state: "reading", queued: 0, prompt_read: 0, prompt_total: total };
}

function getJson(root: string, path: string, signal: AbortSignal): Promise<any> {
	return fetch(`${root}${path}`, { signal }).then(async (res) => {
		if (!res.ok) throw new Error(`HTTP ${res.status}`);
		return res.json();
	});
}

export function ensureStrataTelemetry(root: string, onDone: () => void, force = false): void {
	const c = telemetryCache();
	if (!force && c && c.root === root && !c.loading && Date.now() - c.at < TELEMETRY_TTL_MS) return;
	if (c && c.loading && c.root === root) return; // load in flight
	gt_.__piStrataTelemetry = {
		root,
		at: Date.now(),
		data: c?.data ?? null,
		live: c?.live ?? null,
		error: null,
		loading: true,
	};
	const ctrl = new AbortController();
	const timer = setTimeout(() => ctrl.abort(), 5_000);
	const settle = (data: any | null, live: any | null, error: string | null) => {
		gt_.__piStrataTelemetry = { root, at: Date.now(), data, live, error, loading: false };
		onDone();
	};
	void Promise.allSettled([getJson(root, "/v1/telemetry", ctrl.signal), getJson(root, "/metrics", ctrl.signal)]).then(
		([tel, met]) => {
			const data = tel.status === "fulfilled" ? tel.value : null;
			const live = met.status === "fulfilled" ? (met.value?.live ?? null) : null;
			settle(data, live, tel.status === "fulfilled" ? null : String((tel.reason as Error)?.message ?? tel.reason));
		},
	);
}

// ── snapshot readers ────────────────────────────────────────

// Prefill progress from the /metrics live view: the server marks the engine
// "reading" while it works through the prompt, with prompt_read/prompt_total
// counting the freshly-read tokens against the whole prompt (cache hits are
// not re-read, so reused tokens are already out of prompt_total). prompt_read
// lags one engine tick behind the state flip (null for a moment); treat that
// as 0% so the meter shows from the first sample. Null when nothing is in
// prefill.
export function strataPrefill(live: any): { pct: number; read: number; total: number } | null {
	if (live?.state !== "reading") return null;
	const total = live.prompt_total;
	if (typeof total !== "number" || total <= 0) {
		const fallback = live.prompt_tokens;
		if (typeof fallback !== "number" || fallback <= 0) return null;
		return { pct: 0, read: 0, total: fallback };
	}
	const read = typeof live.prompt_read === "number" ? live.prompt_read : 0;
	return { pct: Math.min(100, (read / total) * 100), read, total };
}

// The engine's state, mirroring what `strata monitor` shows: IDLE, READING
// (prefill), GENERATING, QUEUED (requests waiting for a slot) — plus the
// lazy-load pair: UNLOADED (the model is not resident) and STARTING (a load
// is in flight). The /metrics live view says "unloaded" both while the model
// sits unloaded and while the engine boots, so the two are told apart by
// requests waiting on the engine (queued/active — a load only happens because
// a request asked for it). The caller renders ERROR itself when the server is
// unreachable (no snapshot at all).
export function strataEngineState(
	data: any,
	live: any,
): "idle" | "reading" | "generating" | "queued" | "unloaded" | "starting" | null {
	const state = live?.state;
	if (state === "reading") return "reading";
	if (state === "generating") return "generating";
	if (state === "unloaded") {
		const queued = data?.work?.queued;
		const active = data?.work?.active;
		const liveQueued = live?.queued;
		const waiting =
			(typeof queued === "number" && queued > 0) ||
			(typeof active === "number" && active > 0) ||
			(typeof liveQueued === "number" && liveQueued > 0);
		return waiting ? "starting" : "unloaded";
	}
	const queued = data?.work?.queued;
	if (typeof queued === "number" && queued > 0) return "queued";
	return "idle";
}

// ── asserting an in-flight lazy load ─────────────────────────────
//
// The queue-count heuristic above only catches a load while requests wait on
// the engine's fifo, which for a lone pi request is a microsecond window: the
// server drops its queue count the moment the loading thread takes the fifo,
// so a model loading looks exactly like sitting unloaded on the wire
// (busy=false, queued=0, loaded=false — terminal/serve/server.py load()).
// The load itself need not be guessed at, though: every generation request
// against an unloaded model loads it. So while a pi run is live
// (agent_start..agent_settled), an "unloaded" reading means the run's next
// request is loading or about to — assert STARTING locally. No false
// positive: a resident model never reads "unloaded".
export function strataRunLiveSet(on: boolean): void {
	gt_.__piStrataRunLive = on;
}

export function strataRunLive(): boolean {
	return gt_.__piStrataRunLive === true;
}

// A manual POST /load (the entry's /load command) asserts a load exactly
// like a live pi run does — same wire picture: the loading thread holds the
// fifo, so the server reads "unloaded" with an empty queue until the model
// is resident. Set while the request is in flight.
export function strataManualLoadSet(on: boolean): void {
	gt_.__piStrataManualLoad = on;
}

export function strataEffectiveEngineState(
	data: any,
	live: any,
): "idle" | "reading" | "generating" | "queued" | "unloaded" | "starting" | null {
	const state = strataEngineState(data, live);
	if (state === "unloaded" && (gt_.__piStrataRunLive === true || gt_.__piStrataManualLoad === true))
		return "starting";
	return state;
}

// The full model id the SERVER reports (e.g. "swift-qwen4-35b-a3b-iq3_xxs") —
// richer than the pi-side model id, which is often a short alias.
export function strataModel(data: any): string | null {
	const id = data?.model?.id;
	return typeof id === "string" && id !== "" ? id : null;
}

export interface StrataMem {
	used: number;
	total: number;
}

export function strataMem(data: any): { ram: StrataMem | null; vram: StrataMem | null; gpuUtil: number | null } {
	const ramTotal = data?.ram?.total;
	const ram =
		typeof ramTotal === "number" && ramTotal > 0 ? { used: data.ram.used ?? 0, total: ramTotal } : null;
	let used = 0;
	let total = 0;
	let util: number | null = null;
	let seen = false;
	for (const d of data?.devices ?? []) {
		if (typeof d?.mem_total !== "number" || d.mem_total <= 0) continue;
		seen = true;
		used += d.mem_used ?? 0;
		total += d.mem_total;
		if (typeof d.util === "number") util = util === null ? d.util : Math.max(util, d.util);
	}
	return { ram, vram: seen ? { used, total } : null, gpuUtil: util };
}

// ── reachability + unit availability ────────────────────────

export async function strataReachable(root: string): Promise<boolean> {
	try {
		const res = await fetch(`${root}/health`, { signal: AbortSignal.timeout(HEALTH_TIMEOUT_MS) });
		return res.ok;
	} catch {
		return false;
	}
}

// Memoized "server answered /health" so a burst of inputs doesn't fan out
// probes (and so a healthy server never adds latency to typing).
export async function strataReachableCached(root: string): Promise<boolean> {
	const memo = gt_.__piStrataUp as { root: string; at: number } | undefined;
	if (memo && memo.root === root && Date.now() - memo.at < 5_000) return true;
	const up = await strataReachable(root);
	if (up) gt_.__piStrataUp = { root, at: Date.now() };
	return up;
}

// Whether the machine pi runs on can start the server itself. A read-only
// systemctl verb (allowed for the unprivileged user), cached for a few
// minutes because the answer only changes across reconfigurations.
export function strataUnitAvailable(): boolean {
	const c = gt_.__piStrataUnit as { at: number; available: boolean } | undefined;
	if (c && Date.now() - c.at < UNIT_CACHE_TTL_MS) return c.available;
	let available = false;
	try {
		const out = execFileSync("systemctl", ["list-unit-files", STRATA_UNIT], {
			stdio: ["ignore", "pipe", "ignore"],
			timeout: 3_000,
		}).toString();
		available = new RegExp(`^${STRATA_UNIT.replace(/\./g, "\\.")}\\s`, "m").test(out);
	} catch {
		available = false;
	}
	gt_.__piStrataUnit = { at: Date.now(), available };
	return available;
}

// Live unit state ("active" | "activating" | "failed" | "inactive" |
// "unknown") for polling during a start attempt. Never cached.
export function strataUnitState(): string {
	try {
		return execFileSync("systemctl", ["is-active", STRATA_UNIT], {
			stdio: ["ignore", "pipe", "ignore"],
			timeout: 3_000,
		})
			.toString()
			.trim();
	} catch {
		return "unknown";
	}
}
