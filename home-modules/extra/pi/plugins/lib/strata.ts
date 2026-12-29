// Shared Strata plumbing for strata.ts (the start-when-down gate) and the
// statusline (the telemetry line). Strata serves local models behind an
// OpenAI-compatible API; the server exposes the exact JSON `strata monitor
// --json` prints at GET {root}/v1/telemetry, so neither consumer needs the
// strata CLI at runtime.
//
// Instantiated once per importing extension entry, so ALL cross-extension
// state lives on globalThis ("__piStrata*" keys); /reload keeps it.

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
// One cache entry, refreshed at most every TELEMETRY_TTL_MS. TWO endpoints
// feed it: /v1/telemetry (server state, RAM/VRAM; per-request rows stay
// "admitted" for the whole prefill on single-slot engines) and /metrics's
// `live` view (prompt_read/prompt_total in real time — the prefill meter's
// source). A metrics failure must not lose the telemetry half.

export interface StrataTelemetry {
	root: string;
	at: number;
	data: any | null;
	live: any | null;
	requests: any[] | null;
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

// Snap the cached live view to idle at run settle: the run's request is
// complete server-side, so the chip flips to IDLE this render; the next poll
// overwrites the snap.
export function strataSnapIdle(): void {
	const c = telemetryCache();
	if (c?.live) c.live = { ...c.live, state: "idle", queued: 0 };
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
	if (!force && c && c.loading && c.root === root) return; // load in flight
	gt_.__piStrataTelemetry = {
		root,
		at: Date.now(),
		data: c?.data ?? null,
		live: c?.live ?? null,
		requests: c?.requests ?? null,
		error: null,
		loading: true,
	};
	const ctrl = new AbortController();
	const timer = setTimeout(() => ctrl.abort(), 5_000);
	const settle = (data: any | null, live: any | null, requests: any[] | null, error: string | null) => {
		gt_.__piStrataTelemetry = { root, at: Date.now(), data, live, requests, error, loading: false };
		strataCorrelate();
		onDone();
	};
	void Promise.allSettled([getJson(root, "/v1/telemetry", ctrl.signal), getJson(root, "/metrics", ctrl.signal)]).then(
		([tel, met]) => {
			const data = tel.status === "fulfilled" ? tel.value : null;
			const live = met.status === "fulfilled" ? (met.value?.live ?? null) : null;
			const requests =
				met.status === "fulfilled" && Array.isArray(met.value?.requests) ? met.value.requests : null;
			settle(data, live, requests, tel.status === "fulfilled" ? null : String((tel.reason as Error)?.message ?? tel.reason));
		},
	);
}

// ── snapshot readers ────────────────────────────────────────

// Prefill progress from the /metrics live view: the server marks the engine
// "reading" while it works through the prompt, with prompt_read/prompt_total
// counting the freshly-read tokens against the whole prompt. prompt_read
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
// (prefill), GENERATING, QUEUED, UNLOADED (the model is not resident) and
// STARTING (a load is in flight). /metrics says "unloaded" both while the
// model sits unloaded and while the engine boots — told apart by requests
// waiting on the engine. The caller renders ERROR when the server is
// unreachable.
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
// The queue-count heuristic only catches a load while requests wait on the
// fifo — for a lone pi request that is a microsecond window, so a loading
// model looks unloaded on the wire (busy=false, queued=0, loaded=false —
// terminal/serve/server.py load()). Every generation request against an
// unloaded model loads it, so while a pi run is live an "unloaded" reading
// means the next request is loading: assert STARTING locally.
export function strataRunLiveSet(on: boolean): void {
	gt_.__piStrataRunLive = on;
}

export function strataRunLive(): boolean {
	return gt_.__piStrataRunLive === true;
}

// ── request correlation ─────────────────────────────────────
//
// The server never tells a client its own request id, but it exposes every
// in-flight request (work.requests rows: id/state/queued_at) and which request
// each engine slot holds (work.slots[].request_id). The statusline stamps the
// moment it sends a request (fetch patch below); the newest in-flight row
// queued at or after that stamp is this instance's request. The chip then
// colors only while THAT request is being served — admitted, reading or
// decoding — not merely while this instance has a run in flight.

export function strataNoteRequestSent(at: number): void {
	gt_.__piStrataSentAt = at;
	gt_.__piStrataMyReq = null; // a new send supersedes the old correlation
}

export function strataSentAt(): number | null {
	const t = gt_.__piStrataSentAt;
	return typeof t === "number" ? t : null;
}

// Live decode rate from the /metrics live view: the server's own windowed
// rate while generating (null otherwise); tok_s_mean covers the first moments
// of a request, before the window fills.
export function strataLiveRate(cache: StrataTelemetry | null): number | null {
	if (cache?.live?.state !== "generating") return null;
	const t = cache.live.tok_s;
	if (typeof t === "number" && t > 0) return t;
	const m = cache.live.tok_s_mean;
	if (typeof m === "number" && m > 0) return m;
	return null;
}

// Prefill rate while the engine reads the prompt: its mean over newly-read
// tokens, null until the engine reports it (lags the state flip a tick or
// two).
export function strataPrefillRate(cache: StrataTelemetry | null): number | null {
	if (cache?.live?.state !== "reading") return null;
	const p = cache.live.prefill_tok_s_mean;
	if (typeof p === "number" && p > 0) return p;
	return null;
}

// The most recent completed request's decode rate at or after `since` (a
// request-send timestamp): rows carry `time` (server-side start) and
// `decode_tok_s`. Null when no matching row is cached yet.
export function strataCompletedRate(since: number): number | null {
	const rows = telemetryCache()?.requests;
	if (!Array.isArray(rows)) return null;
	let best: any = null;
	for (const r of rows) {
		if (typeof r?.time !== "number" || r.time < since) continue;
		const rate = r.decode_tok_s;
		if (typeof rate !== "number" || rate <= 0) continue;
		if (best == null || r.time > best.time) best = r;
	}
	return best != null ? best.decode_tok_s : null;
}

export function strataMyReqClear(): void {
	gt_.__piStrataMyReq = null;
}

export interface StrataMyRequest {
	id: string;
	state: string;
	served: boolean;
}

export function strataMyRequest(): StrataMyRequest | null {
	return (gt_.__piStrataMyReq as StrataMyRequest | undefined) ?? null;
}

// Being served = the engine is actively working on this request: it holds the
// fifo (admitted), a slot is reading/decoding it, or the row already reads
// reading/decoding. queued and waiting (for a slot) are not.
function strataRowServed(t: StrataTelemetry, id: string): boolean {
	const slots = t.data?.work?.slots;
	if (Array.isArray(slots) && slots.some((s: any) => s?.request_id === id)) return true;
	const rows = t.data?.work?.requests;
	const row = Array.isArray(rows) ? rows.find((r: any) => r?.id === id) : null;
	return row != null && (row.state === "admitted" || row.state === "reading" || row.state === "decoding");
}

export function strataCorrelate(): void {
	const t = strataTelemetry();
	if (!t || !t.data) return;
	const sentAt = gt_.__piStrataSentAt as number | undefined;
	const my = gt_.__piStrataMyReq as StrataMyRequest | undefined;
	if (sentAt == null) {
		gt_.__piStrataMyReq = null;
		return;
	}
	const rows = Array.isArray(t.data.work?.requests) ? t.data.work.requests : [];
	if (my) {
		const row = rows.find((r: any) => r?.id === my.id);
		if (row) {
			my.state = row.state;
			my.served = strataRowServed(t, my.id);
			return;
		}
		gt_.__piStrataMyReq = null; // left the in-flight set: finished
		return;
	}
	let best: any = null;
	for (const row of rows) {
		if (typeof row?.queued_at === "number" && row.queued_at * 1000 >= sentAt) {
			if (best == null || row.queued_at > best.queued_at) best = row;
		}
	}
	if (best) {
		gt_.__piStrataMyReq = { id: best.id, state: best.state, served: strataRowServed(t, best.id) };
	}
}

// Stamp every POST this process makes to the strata server's model API. The
// statusline keeps __piStrataRoot current; matching on it keeps other
// providers' requests out. Installed once (globalThis flag) like the
// openrouter routing patch.
export function installStrataRequestPatch(): void {
	const gt = globalThis as Record<string, unknown> & { fetch: typeof fetch };
	const flag = gt as { __piStrataFetchPatched?: boolean };
	if (flag.__piStrataFetchPatched) return;
	flag.__piStrataFetchPatched = true;
	const original = gt.fetch.bind(gt);
	gt.fetch = async (input: any, init?: any) => {
		try {
			const url = typeof input === "string" ? input : input instanceof URL ? input.href : (input?.url as string) ?? "";
			const root = gt.__piStrataRoot as string | undefined;
			if (root && url.startsWith(root) && init?.method === "POST") {
				const path = url.slice(root.length).split("?")[0];
				if (path === "/v1/chat/completions" || path === "/v1/messages" || path === "/v1/responses") {
					strataNoteRequestSent(Date.now());
				}
			}
		} catch {
			// the patch must never break the real request
		}
		return original(input, init);
	};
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
