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

function getJson(root: string, path: string, signal: AbortSignal): Promise<any> {
	return fetch(`${root}${path}`, { signal }).then(async (res) => {
		if (!res.ok) throw new Error(`HTTP ${res.status}`);
		return res.json();
	});
}

export function ensureStrataTelemetry(root: string, onDone: () => void): void {
	const c = telemetryCache();
	if (c && c.root === root && !c.loading && Date.now() - c.at < TELEMETRY_TTL_MS) return;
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
// (prefill), GENERATING, QUEUED (requests waiting for a slot). The caller
// renders ERROR itself when the server is unreachable (no snapshot at all).
export function strataEngineState(
	data: any,
	live: any,
): "idle" | "reading" | "generating" | "queued" | null {
	const state = live?.state;
	if (state === "reading") return "reading";
	if (state === "generating") return "generating";
	const queued = data?.work?.queued;
	if (typeof queued === "number" && queued > 0) return "queued";
	return "idle";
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
