// Pi statusline — port of the Claude Code statusline.
// Shows the model, thinking level (effort), a context-usage meter, session
// spend, a prompt-cache hit rate, and the git repo + branch. Toggle with
// /statusbar; auto-enables
// in TUI sessions. (The Claude 5h/7d rate-limit meters have no pi equivalent
// and are replaced by the spend indicator.)
//
// Clicking the model chip (or the routing info line) expands an OpenRouter
// routing line: the upstream provider actually serving requests this
// session, with its quantization/uptime/throughput/billed cost. That line
// also carries a "(change provider)" click target into the provider-pin
// dialog, which lives in pin-provider.ts + lib/openrouter.ts — including
// the pin state and the request injection that enforces it.
//
// Plan quota replaces the routing line for gateway models: OpenCode Go's three
// dollar-metered windows (lib/opencode.ts) and Command Code's two credit
// windows plus its remaining credit pool (lib/commandcode.ts). Both libs read
// the provider's own quota endpoint with the session's API key.
//
// While the agent is working (between agent_start and agent_settled) the
// effort label animates: the level's color pulses through grey text, and
// "maximum" gets a rolling rainbow. A live tok/s meter (rolling 3s window
// over output tokens) and turn timer sit between the ctx bar and spend
// meter while streaming; once the turn settles they freeze into a dimmed
// summary of the last turn. A session-wide prompt-cache hit rate sits to
// the right of the tok/s meter in both states.
//
// Uses raw ANSI codes matching claude-statusline.sh so the palette matches
// the terminal theme, not pi's internal theme.

import { execFileSync } from "node:child_process";
import { basename } from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { truncateToWidth, visibleWidth } from "@earendil-works/pi-tui";
import { linkWrap, registerActionUrlHandler } from "./lib/custom-ui.ts";
import {
	ensureOpencodeUsage,
	isOpencodeGoModel,
	opencodeUsage,
	type OpencodeUsage,
} from "./lib/opencode.ts";
import {
	commandcodeUsage,
	ensureCommandcodeUsage,
	isCommandcodeModel,
	type CommandcodeWindow,
} from "./lib/commandcode.ts";
import {
	ensureStrataTelemetry,
	isStrataModel,
	strataMem,
	strataPrefill,
	strataLive,
	strataModel,
	strataRoot,
	strataSnapIdle,
	strataSnapReading,
	strataEffectiveEngineState,
	strataRunLive,
	strataRunLiveSet,
	strataTelemetry,
} from "./lib/strata.ts";
import {
	PIN_URL,
	endpointFor,
	ensureEndpointData as ensureEndpointDataLib,
	installRoutingFetchPatch,
	openPinDialog,
	orPins,
	pinDisplayName,
	routing,
	setSharedUiCtx,
} from "./lib/openrouter.ts";

const BAR_WIDTH = 10;
const BRANCH_ICON = "\ue725"; // same git branch glyph as claude-statusline.sh

const RESET = "\x1b[0m";
const BOLD = "\x1b[1m";
const DIM = "\x1b[2m";
const GREEN = "\x1b[32m";
const YELLOW = "\x1b[33m";
const RED = "\x1b[31m";
const CYAN = "\x1b[36m";
const PURPLE = "\x1b[35m";
const BLUE = "\x1b[34m";

const TICK_MS = 120;

const SEP_FULL = `${DIM}  |  ${RESET}`;
const SEP_COMPACT = `${DIM} | ${RESET}`;

// Fit the status line by degrading chips, one step at a time in
// DEGRADE_ORDER — the least informative chips give way first. A chip's last
// variant may be null: hidden entirely, which is preferred over squeezing
// the text together (no space between emoji and number). The final
// truncateToWidth is only a safety net.
const DEGRADE_ORDER = ["cache", "spend", "tok", "ctx", "repo", "model"];

// strata telemetry line: prefill bar gives way first, engine state last;
// VRAM hides before RAM (RAM is the higher-priority memory readout)
const STRATA_DEGRADE_ORDER = [
  "strata-prefill",
  "strata-vram",
  "strata-ram",
  "strata-model",
  "strata-state",
];

type Chip = { tag: string; v: (string | null)[]; noSep?: boolean };

function fitChips(chips: Chip[], width: number, order: string[] = DEGRADE_ORDER): string {
  if (chips.length === 0) return "";
  const byTag = new Map(chips.map((c) => [c.tag, c]));
  const lv = new Map<string, number>(chips.map((c) => [c.tag, 0]));
  const cur = (c: Chip) => c.v[lv.get(c.tag)!];
  // noSep chips (a chip that belongs to the one before it, e.g. strata's
  // prefill meter next to the engine state) join with a plain space
  const joinChips = (list: Chip[], sep: string) => {
    let out = "";
    let first = true;
    for (const c of list) {
      const s = cur(c);
      if (s == null) continue;
      if (!first) out += c.noSep ? " " : sep;
      out += s;
      first = false;
    }
    return out;
  };
  const widthOf = (list: Chip[], sep: string) => visibleWidth(joinChips(list, sep));
  // one chip-step per width check, highest priority first
  let changed = true;
  while (changed && widthOf(chips, SEP_COMPACT) > width) {
    changed = false;
    for (const tag of order) {
      const c = byTag.get(tag);
      const i = lv.get(tag)!;
      if (c && i < c.v.length - 1) {
        lv.set(tag, i + 1);
        changed = true;
        break;
      }
    }
  }
  // if even the shortest variants can't fit, tail chips drop off entirely
  // (repo first) — a whole abbreviated chip beats a half-ellipsized one
  let list = chips;
  while (list.length > 1 && widthOf(list, "") > width) list = list.slice(0, -1);
  // separators give way next: compact first, then a half-space
  const degraded = list.some((c) => lv.get(c.tag)! > 0);
  const candidates = degraded ? [SEP_COMPACT, " "] : [SEP_FULL, SEP_COMPACT, " "];
  const sep = candidates.find((s) => widthOf(list, s) <= width) ?? candidates[candidates.length - 1];
  return truncateToWidth(joinChips(list, sep), width);
}

// Click targets for the routing expansion: the model name and the expanded
// info line carry ROUTING_URL (toggle), the expanded line carries PIN_URL
// (provider picker, owned by pin-provider.ts's lib) as a SIBLING span —
// OSC 8 does not stack, so the button must never be wrapped inside the
// line's link (fullscreen only — linkWrap is inert otherwise, and pi never
// sees the click in regular mode anyway).
const ROUTING_URL = "pi-action://statusline/routing";

// OpenRouter's billed cost for the captured routing line
function fmtRoutingCost(cost: number): string {
	if (cost === 0) return "$0";
	return `$${cost >= 0.01 ? cost.toFixed(2) : cost.toFixed(5)}`;
}

const RAINBOW = [RED, YELLOW, GREEN, CYAN, BLUE, PURPLE];
const LEVEL_COLORS: Record<string, string> = {
  low: YELLOW,
  medium: GREEN,
  high: BLUE,
  xhigh: PURPLE,
};

// green < 50%, yellow < 75%, red >= 75%
function pctColor(pct: number): string {
  if (pct < 50) return GREEN;
  if (pct < 75) return YELLOW;
  return RED;
}

// output tok/s: red < 30, yellow < 80, green >= 80
function tokColor(rate: number): string {
  if (rate < 30) return RED;
  if (rate < 80) return YELLOW;
  return GREEN;
}

// prompt-cache hit rate: green >= 80%, yellow >= 50%, red below
function hitColor(pct: number): string {
  if (pct >= 80) return GREEN;
  if (pct >= 50) return YELLOW;
  return RED;
}

// Session-wide prompt-cache hit rate over the current branch: cached prompt
// tokens vs all prompt tokens (non-cache input + cache reads + cache writes;
// writes count as misses — the first turn of a session always is one).
// Returns null until some assistant usage exists (e.g. a brand-new session).
// liveRead/livePrompt fold in the in-flight request's input-side usage, which
// isn't in the branch yet (message_end fires before persistence).
function cacheHitPct(ctx: any, liveRead = 0, livePrompt = 0): number | null {
  let read = 0;
  let prompt = 0;
  for (const e of ctx.sessionManager.getBranch()) {
    if (e.type === "message" && e.message.role === "assistant") {
      const u = e.message.usage;
      if (!u) continue;
      read += u.cacheRead ?? 0;
      prompt += (u.cacheRead ?? 0) + (u.input ?? 0) + (u.cacheWrite ?? 0);
    }
  }
  read += liveRead;
  prompt += livePrompt;
  if (prompt === 0) return null;
  return (read / prompt) * 100;
}

function bar(pct: number, color: (pct: number) => string = pctColor): string {
  const filled = Math.min(BAR_WIDTH, Math.round((pct / 100) * BAR_WIDTH));
  const empty = BAR_WIDTH - filled;
  return color(pct) + "█".repeat(filled) + DIM + "░".repeat(empty) + RESET;
}

function meter(label: string, pct: number, resetSuffix = ""): string {
  return `${BOLD}${CYAN}${label}${RESET} ${bar(pct)} ${pctColor(pct)}${BOLD}${pct}%${RESET}${resetSuffix}`;
}

// Same style as reset_label in claude-statusline.sh (the rate-limit timers).
function dimPart(text: string): string {
  return `${DIM}${text}${RESET}`;
}

function rainbowLabel(label: string, shift: number): string {
  let out = "";
  for (let i = 0; i < label.length; i++) {
    const c = RAINBOW[(((i - shift) % RAINBOW.length) + RAINBOW.length) % RAINBOW.length];
    out += `${BOLD}${c}${label[i]}`;
  }
  return `${out}${RESET}`;
}

function modelPart(model: { id: string; name?: string } | undefined): string {
  if (!model?.id) return "";
  // Prefer the registry display name, minus the "Vendor: " prefix (e.g.
  // "Z.ai: GLM 5.3 Flash" -> "GLM 5.3 Flash"), with dashes as spaces
  // ("Kimi-K2.5" -> "Kimi K2.5")
  const display = (model.name ?? model.id).replace(/^[^:]+:\s+/, "").replaceAll("-", " ");
  return `${BOLD}${PURPLE}◆ ${display}${RESET}`;
}

function sessionSpend(ctx: any): number {
  let total = 0;
  for (const e of ctx.sessionManager.getBranch()) {
    if (e.type === "message" && e.message.role === "assistant") {
      total += e.message.usage?.cost?.total ?? 0;
    }
  }
  return total;
}

function fmtDuration(ms: number): string {
  const s = Math.round(ms / 1000);
  if (s < 60) return `${s}s`;
  return `${Math.floor(s / 60)}m${String(s % 60).padStart(2, "0")}s`;
}

// Same style as reset_label in claude-statusline.sh (the rate-limit timers):
// a dimmed countdown to the window reset, appended after the meter. A days
// tier is added on top for windows longer than the shell script's 7-day max
// (the Go plan's monthly window resets ~30 days out). Accepts an ISO stamp
// (OpenCode Go) or epoch milliseconds (Command Code).
function resetLabel(resetsAt: string | number | undefined): string {
  if (resetsAt === undefined) return "";
  const at = typeof resetsAt === "number" ? resetsAt : Date.parse(resetsAt);
  const diff = (at - Date.now()) / 1000;
  if (!Number.isFinite(diff) || diff <= 0) return "";
  if (diff >= 86400)
    return ` ${DIM}${Math.floor(diff / 86400)}d${String(Math.floor((diff % 86400) / 3600)).padStart(2, "0")}h${RESET}`;
  if (diff >= 3600)
    return ` ${DIM}${Math.floor(diff / 3600)}h${String(Math.floor((diff % 3600) / 60)).padStart(2, "0")}m${RESET}`;
  if (diff >= 60) return ` ${DIM}${Math.floor(diff / 60)}m${RESET}`;
  return ` ${DIM}${Math.floor(diff)}s${RESET}`;
}

// Moon-phase emoji for the monthly meter: the rendered phase tracks the
// real moon. Sun and moon ecliptic longitudes from the compact trig
// approximations SunCalc uses (github.com/mourner/suncalc, BSD) — their
// difference is the phase angle, accurate to well under a degree, far
// beyond what an 8-emoji scale can express. The old mean-synodic-month
// trick drifted ~1 day and sat on the 🌑/🌒 boundary half the time.
const RAD = Math.PI / 180;
const MOON_PHASE_EMOJI = ["🌑", "🌒", "🌓", "🌔", "🌕", "🌖", "🌗", "🌘"];

function moonEmoji(now = Date.now()): string {
  // days since J2000 (suncalc's toDays)
  const d = now / 86400000 - 0.5 + 2440588 - 2451545;
  const sunM = RAD * (357.5291 + 0.98560028 * d);
  const sunL =
    RAD * (280.46 + 0.9856474 * d) +
    RAD * 1.9148 * Math.sin(sunM) +
    RAD * 0.02 * Math.sin(2 * sunM);
  const moonM = RAD * (134.963 + 13.064993 * d);
  const moonL = RAD * (218.316 + 13.176396 * d) + RAD * 6.289 * Math.sin(moonM);
  // 0 new · ¼ first quarter · ½ full · ¾ last quarter
  const phase = ((((moonL - sunL) / (2 * Math.PI)) % 1) + 1) % 1;
  return MOON_PHASE_EMOJI[Math.round(phase * 8) % 8];
}

function repoName(cwd: string): string {
  try {
    const url = execFileSync("git", ["remote", "get-url", "origin"], {
      cwd,
      stdio: ["ignore", "pipe", "ignore"],
    })
      .toString()
      .trim();
    return basename(url).replace(/\.git$/, "");
  } catch {
    return basename(cwd);
  }
}

export default function statuslineExtension(pi: ExtensionAPI) {
  let enabled = false;
  let tuiRef: { requestRender(): void } | null = null;
  let cachedRepo: string | null = null;
  let uiCtx: any = null;

  // Quota refresh when a plan usage line is (or may be) visible. The render
  // path also calls ensure, but message_end is where spending actually moved
  // the bars. Both libs no-op when the current model is not theirs, so one
  // call covers whichever gateway the session is on.
  const ensureUsage = (ctx: any) => {
    const onDone = () => tuiRef?.requestRender();
    ensureOpencodeUsage(ctx?.model, onDone);
    ensureCommandcodeUsage(ctx?.model, onDone);
  };

  // Background prefetch for the quota meters: without this the first click on
  // the model chip waited on the network before the meters drew. Warm once as
  // soon as a session exists, then keep the cache fresh every couple of
  // minutes (the libs' TTL + in-flight dedup still gate the real fetches).
  // The interval re-reads uiCtx each fire, so a model switch redirects it at
  // the current gateway; unref'd so it never holds the process open.
  const QUOTA_PREFETCH_MS = 120_000;
  let prefetchTimer: ReturnType<typeof setInterval> | null = null;

  const stopPrefetch = () => {
    if (prefetchTimer) {
      clearInterval(prefetchTimer);
      prefetchTimer = null;
    }
  };

  const startPrefetch = (ctx: any) => {
    ensureUsage(ctx);
    if (prefetchTimer) return;
    prefetchTimer = setInterval(() => ensureUsage(uiCtx), QUOTA_PREFETCH_MS);
    prefetchTimer.unref?.();
  };

  // Routing expansion: clicking the model name (or the info line itself)
  // toggles a second footer line describing the OpenRouter routing. Clicks
  // arrive as OSC 8 pi-action links resolved by the custom-ui suite's
  // openUrl patch (fullscreen only); the handler is registered on the lib's
  // globalThis registry so it survives /reload as long as the URL is ours.
  // The default follows the model: a strata model gets its telemetry line
  // EXPANDED out of the box; an explicit click wins over the default until
  // the user toggles again.
  let expandedOverride: boolean | null = null;
  const isExpanded = () => expandedOverride ?? isStrataModel(uiCtx?.model);

  const ensureEndpointData = () => ensureEndpointDataLib(uiCtx?.model, () => tuiRef?.requestRender());

  // id-keyed so a /reload replaces this registration instead of stacking a
  // stale closure that would swallow the click (the dead instance's handler
  // is consulted first and flips state nothing renders anymore)
  registerActionUrlHandler(
    (url) => {
      if (url === ROUTING_URL) {
        expandedOverride = !isExpanded();
        if (expandedOverride) {
          ensureEndpointData();
          ensureUsage(uiCtx);
        }
        syncStrataTimer();
        return true;
      }
      // fallbacks for the pin URLs — normally owned by pin-provider.ts via
      // the lib (its handler usually claims them first)
      if (url === PIN_URL) {
        expandedOverride = true;
        ensureEndpointData();
        ensureUsage(uiCtx);
        void openPinDialog(uiCtx, { onRequestRender: () => tuiRef?.requestRender() });
        return true;
      }
      const sortMatch = /^pi-action:\/\/pin-provider\/sort\/(\d)$/.exec(url);
      if (sortMatch) {
        const sink = (globalThis as Record<string, unknown>).__piOpenrouterSortSink as
          | ((col: number) => void)
          | undefined;
        sink?.(Number(sortMatch[1]));
        return true;
      }
      return false;
    },
    "statusline",
  );

  installRoutingFetchPatch();
  // the lib's dialog needs a session ctx even when opened from its own
  // action-URL handler; the footer holds the freshest one
  pi.on("session_start", (_event, ctx) => setSharedUiCtx(ctx));
  routing().bump = () => tuiRef?.requestRender();

  // Animation state: a tick timer that runs while the agent is working
  // (drives the max-effort rainbow and keeps the turn timer ticking).
  let waiting = false;
  let timer: ReturnType<typeof setInterval> | null = null;
  let tickCount = 0;

  // tok/s + turn timer state. rate is a rolling rate over the last
  // RATE_WINDOW_MS of output tokens; turnTokens is a cumulative counter —
  // monotonic WITHIN a message (samples are only ever pushed upwards, so the
  // rate can never go negative) but settled against the message's final
  // usage.output at message_end, which may step it DOWN when the char
  // estimate overshot; frozen holds the settled turn's summary.
  const RATE_WINDOW_MS = 3000;
  let turnStart: number | null = null;
  let elapsedMs = 0;
  let samples: { t: number; tokens: number }[] = [];
  let rate: number | null = null;
  // per-message accounting: usage.output restarts at 0 for each assistant
  // message in the turn, and some providers report non-cumulative or
  // decreasing values mid-stream, so reconcile per message and clamp.
  let curMsgKey: string | number | null = null;
  let msgStart = 0; // turnTokens when this message started
  let msgCounted = 0; // highest usage.output seen for this message
  let msgEst = 0; // estimate-based tokens for this message
  let msgChars = 0; // chars buffered for the estimate, reduced by 4 per token
  let msgStreamStart: number | null = null; // first token of this message
  let lastTokT: number | null = null; // time of the most recent token
  let streamMs = 0; // time spent actually receiving tokens (TTFT excluded)
  let turnTokens = 0;
  // in-flight request's input-side usage for the cache hit meter (overwritten
  // per message_update; zeroed on message_end so it never double-counts with
  // the branch, where the message lands right after)
  let liveRead = 0;
  let livePrompt = 0;
  // starts with a placeholder so the meter is visible before the first turn
  let frozen: { rate: number | null; ms: number } = { rate: null, ms: 0 };
  let lastTokRender = 0;

  // Close the current message's streaming span. Closes at the last token's
  // timestamp — NOT "now" — because by the time the next message's first
  // update arrives, tool execution and the provider round-trip have already
  // happened, and counting them would deflate the streaming average.
  const closeStreamingSpan = () => {
    if (msgStreamStart != null && lastTokT != null && lastTokT > msgStreamStart) {
      streamMs += lastTokT - msgStreamStart;
    }
    msgStreamStart = null;
  };

  const syncTimer = (ctx?: any) => {
    const wanted = waiting; // tick while working: rainbow + turn timer refresh
    if (wanted && !timer) {
      timer = setInterval(() => {
        tickCount++;
        if (waiting && turnStart != null) {
          elapsedMs = Date.now() - turnStart;
          // let the rate expire when nothing has streamed for a while
          const last = samples[samples.length - 1];
          if (last && Date.now() - last.t > RATE_WINDOW_MS) rate = null;
        }
        tuiRef?.requestRender();
      }, TICK_MS);
      // never keep a process alive just for the animation
      timer.unref?.();
    } else if (!waiting && timer) {
      clearInterval(timer);
      timer = null;
    }
  };

  const setFooter = (ctx: any, on: boolean) => {
    uiCtx = ctx;
    ctx.ui.setFooter(
      on
        ? (tui: any, _theme: any, footerData: any) => {
            tuiRef = tui;
            const unsub = footerData.onBranchChange(() => {
              cachedRepo = null;
              tui.requestRender();
            });

            return {
              dispose: () => {
                cachedRepo = null;
                unsub();
              },
              invalidate() {},
              render(width: number): string[] {
                // chips are variant lists (a null variant hides the chip);
                // fitChips degrades them until the line fits the width
                const chips: Chip[] = [];

                // model and effort sit together, like model_part in the Claude script
                // (the model chip carries the routing toggle link)
                const modelName = modelPart(ctx.model);
                const nameBit = modelName ? linkWrap(modelName, ROUTING_URL) : "";

                const level = ctx.thinkingLevel;
                let levelBit = "";
                if (level === "max") {
                  levelBit = rainbowLabel("max", waiting ? tickCount : 0);
                } else if (level) {
                  const color = LEVEL_COLORS[level];
                  levelBit = color
                    ? `${BOLD}${color}${level}${RESET}`
                    : `${DIM}${level}${RESET}`;
                }
                if (nameBit || levelBit) {
                  // the level always survives the short variants — it's the
                  // only part that can't be inferred from the name
                  const trim = (n: number) =>
                    [
                      nameBit ? truncateToWidth(nameBit, n, "…") : "",
                      levelBit,
                    ]
                      .filter(Boolean)
                      .join(" ");
                  chips.push({
                    tag: "model",
                    v: [trim(Number.POSITIVE_INFINITY), trim(14), trim(8)],
                  });
                }

                const usage = ctx.getContextUsage();
                if (usage?.percent != null) {
                  const pct = Math.round(usage.percent);
                  chips.push({
                    tag: "ctx",
                    v: [
                      meter("📁 ctx", pct),
                      `${BOLD}${CYAN}📁${RESET} ${pctColor(pct)}${BOLD}${pct}%${RESET}`,
                      null,
                    ],
                  });
                }

                // tok/s + turn timer between the ctx bar and the spend meter;
                // the cache hit rate gets its own column after them (session-
                // cumulative, so it reads the same live and frozen)
                const r = waiting ? rate : frozen.rate;
                const dur =
                  waiting
                    ? elapsedMs > 0
                      ? fmtDuration(elapsedMs)
                      : ""
                    : fmtDuration(frozen.ms);
                const rateCore = r != null ? `${Math.round(r)}` : "--";
                const rateColor = r != null ? tokColor(r) : DIM;
                const durBit = dur ? `${DIM} · ${RESET}${DIM}${dur}${RESET}` : "";
                chips.push({
                  tag: "tok",
                  v: [
                    // pending until the first rate window fills
                    `${rateColor}${BOLD}⚡ ${rateCore} tok/s${RESET}${durBit}`,
                    `${rateColor}⚡ ${rateCore}t/s${RESET}${durBit}`,
                    null,
                  ],
                });

                const hitPct = cacheHitPct(ctx, liveRead, livePrompt);
                const hitTxt = hitPct != null ? `${Math.round(hitPct)}%` : "--%";
                const hitC = hitPct != null ? hitColor(hitPct) : DIM;
                chips.push({
                  tag: "cache",
                  v: [
                    `${hitC}🎯 ${hitTxt} cache${RESET}`,
                    `${hitC}🎯 ${hitTxt}${RESET}`,
                    null,
                  ],
                });

                const spendTxt = `$${sessionSpend(ctx).toFixed(2)}`;
                chips.push({
                  tag: "spend",
                  v: [dimPart(`💵 ${spendTxt}`), null],
                });

                if (!cachedRepo) cachedRepo = repoName(ctx.cwd);
                const branch = footerData.getGitBranch();
                const repoChip = (b: string | undefined) =>
                  `${BOLD}${YELLOW}${cachedRepo}${RESET}` +
                  (b ? ` ${YELLOW}${BRANCH_ICON} ${b}${RESET}` : "");
                chips.push({
                  tag: "repo",
                  v: [
                    repoChip(branch),
                    repoChip(branch ? truncateToWidth(branch, 10, "…") : undefined),
                    truncateToWidth(repoChip(undefined), 12, "…"),
                  ],
                });

                // single left-aligned line, like the Claude statusline; when
                // it doesn't fit, chips degrade to abbreviated variants
                // instead of the tail being cut off
                const body = fitChips(chips, width);
                const lines = [body];
                const routed = routing(); // before the local `routing` below shadows the lib import
                if (isExpanded()) {
                  const model = ctx.model as { provider?: string; id?: string; baseUrl?: string } | undefined;
                  if (isStrataModel(model)) {
                    // Local Strata server telemetry — same click-toggle slot
                    // the routing line occupies for other providers. The line
                    // is chips like the main one, so it abbreviates instead
                    // of truncating on narrow widths.
                    const root = strataRoot(model);
                    if (root) ensureStrataTelemetry(root, () => tui.requestRender());
                    lines.push(
                      truncateToWidth(
                        linkWrap(
                          fitChips(strataChips(), width, STRATA_DEGRADE_ORDER),
                          ROUTING_URL,
                        ),
                        width,
                      ),
                    );
                  } else if (isOpencodeGoModel(model)) {
                    ensureUsage(ctx);
                    lines.push(
                      truncateToWidth(linkWrap(goUsageLine(), ROUTING_URL), width),
                    );
                  } else if (isCommandcodeModel(model)) {
                    ensureUsage(ctx);
                    lines.push(
                      truncateToWidth(linkWrap(commandCodeUsageLine(), ROUTING_URL), width),
                    );
                  } else {
                  const routing = truncateToWidth(linkWrap(routingLine(), ROUTING_URL), width);
                  // sibling span — the button must not sit inside the line's link
                  const button =
                    model?.provider === "openrouter" && model.id ? linkWrap(" (change provider)", PIN_URL) : "";
                  // endpoint metadata still loading: the … trails the whole line
                  const { loading } = endpointFor(model?.id ?? "", routed.provider);
                  const loadingBit = loading ? `${DIM} …${RESET}` : "";
                  lines.push(truncateToWidth(routing + button + loadingBit, width));
                  }
                }
                return lines;
              },
            };
          }
        : undefined,
    );
  };

  const toggle = (ctx: any) => {
    enabled = !enabled;
    setFooter(ctx, enabled);
    if (enabled) startPrefetch(ctx);
    else stopPrefetch();
    syncStrataTimer();
    ctx.ui.notify(enabled ? "Statusline enabled" : "Default footer restored", "info");
  };

  // Strata telemetry polling: a dedicated 2s timer while the strata line is
  // VISIBLE (footer up, model is strata, line expanded), so the prefill
  // meter stays live even between events. The render path also kicks
  // ensure, for the first paint after each expand.
  let strataTimer: ReturnType<typeof setInterval> | null = null;
  const syncStrataTimer = () => {
    const wanted =
      enabled && isExpanded() && isStrataModel(uiCtx?.model) && strataRoot(uiCtx?.model) != null;
    if (wanted && !strataTimer) {
      strataTimer = setInterval(() => {
        const root = strataRoot(uiCtx?.model);
        if (!root || !isStrataModel(uiCtx?.model)) return;
        ensureStrataTelemetry(root, () => tuiRef?.requestRender());
      }, 2_000);
      strataTimer.unref?.();
      const root = strataRoot(uiCtx?.model);
      if (root) ensureStrataTelemetry(root, () => tuiRef?.requestRender());
    } else if (!wanted && strataTimer) {
      clearInterval(strataTimer);
      strataTimer = null;
    }
  };

  // Second footer line: where OpenRouter is routing the current model.
  // Provider name + billed cost are captured from the live stream (fetch
  // patch above); quantization/uptime/throughput come from OpenRouter's
  // public endpoints API, matched against the routed provider.
  const routingLine = (): string => {
    const model = uiCtx?.model;
    if (model?.provider !== "openrouter" || !model.id) {
      return `${DIM}↳ routing: ${model?.provider ?? "?"}${RESET}`;
    }
    const r = routing();
    const pin = orPins()[model.id];
    if (r.provider === null && r.cost === null && !pin) {
      return `${DIM}↳ openrouter · no routing captured this session${RESET}`;
    }
    const bits: string[] = [];
    if (r.provider !== null) bits.push(`${BOLD}${CYAN}↳ ${r.provider}${RESET}`);
    const { data: ep } = endpointFor(model.id, r.provider);
    if (ep) {
      if (ep.quantization) bits.push(`${PURPLE}${String(ep.quantization).toUpperCase()}${RESET}`);
      if (ep.uptime_last_1d != null) bits.push(`${GREEN}${ep.uptime_last_1d.toFixed(2)}% up${RESET}`);
      if (ep.throughput_last_30m != null) bits.push(`${YELLOW}${Math.round(ep.throughput_last_30m)} tok/s${RESET}`);
    }
    if (r.cost != null) bits.push(`${YELLOW}${fmtRoutingCost(r.cost)}${RESET}`);
    if (pin) {
      const name = pinDisplayName(model.id, pin);
      bits.push(`${BOLD}${GREEN}📌 pin: ${name}${RESET}`);
    }
    return bits.join(`${DIM} · ${RESET}`);
  };

function fmtGiB(bytes: number): string {
	return `${(bytes / 2 ** 30).toFixed(1)} GiB`;
}

// compact variant of fmtGiB for the narrow-width strata chips
function fmtGiBS(bytes: number): string {
	return `${(bytes / 2 ** 30).toFixed(1)}G`;
}

// The harness streams tokens through message_update — a globalThis flag
// (survives /reload) lets the strata line know generation is under way
// without waiting for the telemetry poll to catch up with the engine.
function strataGeneratingSet(on: boolean): void {
	(globalThis as Record<string, unknown>).__piStrataGenerating = on;
}
function strataGenerating(): boolean {
	return !!(globalThis as Record<string, unknown>).__piStrataGenerating;
}

// Footer chips for strata models: what `strata monitor` shows, condensed —
// server state, the prefill meter of the request being read (if any), and
// the RAM/VRAM the engine is holding. Same [full, compact, mini] variant
// lists as the main status line, so fitChips abbreviates instead of
// truncating on narrow widths.
const strataChips = (): Chip[] => {
	const root = strataRoot(uiCtx?.model);
	if (!root) return [{ tag: "strata", v: [`${DIM}↳ strata${RESET}`] }];
	const t = strataTelemetry();
	if (!t || t.root !== root) return [{ tag: "strata", v: [`${DIM}↳ strata · …${RESET}`] }];
	// A refresh must never blank the row: the last snapshot stays on screen
	// while the next one loads (this is what stopped the every-few-seconds
	// flicker); ERROR only when there is no snapshot to show.
	if (!t.data) {
		if (t.loading) return [{ tag: "strata", v: [`${DIM}↳ strata · …${RESET}`] }];
		return [{ tag: "strata", v: [`${RED}↳ strata · ${BOLD}ERROR${RESET}`] }];
	}
	const chips: Chip[] = [
		{ tag: "strata-prefix", v: [`${DIM}↳ strata${RESET}`] },
	];
	// Engine state, mirroring `strata monitor`: IDLE / READING / GENERATING /
	// QUEUED, plus UNLOADED / STARTING for the lazy-load pair (plus ERROR above
	// when the server itself is unreachable). STARTING also rides on the
	// run-live flag: the wire can't tell a load in flight from sitting
	// unloaded, but a live run against an unloaded model is loading.
	const engineState = strataEffectiveEngineState(t.data, strataLive());
	// Tokens are already streaming, so generation is under way now — don't
	// wait for the next poll to catch up with the engine (the read→generate
	// gap this closes is the poll's TTL).
	const chipState = strataGenerating() && engineState ? "generating" : engineState;
	// Only color the live telemetry while THIS pi instance has a run in flight
	// (agent_start..agent_settled) — the only window where the server's state
	// can be its own request. Outside that, the chip reflects whatever traffic
	// the server happens to see (other clients, idle residue), so it renders
	// dim instead of colored. The rest of the line stays informational.
	const live = strataRunLive();
	if (chipState) {
		const chip = chipState.toUpperCase();
		const color =
			!live || chipState === "idle" || chipState === "unloaded"
				? DIM
				: chipState === "generating"
					? GREEN
					: BLUE;
		chips.push({ tag: "strata-state", v: [`${BOLD}${color}${chip}${RESET}`] });
	}
	// Prefill comes from the /metrics live view (t.data.work.requests only
	// fills in on batch-slot engines — see lib/strata.ts). No label: the bar
	// speaks for itself, flat blue — progress, not health. Gated on the chip
	// state, not the raw cache: once tokens are streaming the generating
	// override above hides the bar immediately, instead of leaving it up until
	// the next poll flips the cache to "generating". Shown only for THIS
	// pi's request: another client's prefill would just be noise (the dim
	// chip still says READING).
	const prefill = live && chipState === "reading" ? strataPrefill(strataLive()) : null;
	if (prefill) {
		const pctTxt = `${BLUE}${Math.round(prefill.pct)}%${RESET}`;
		chips.push({
			tag: "strata-prefill",
			v: [`${bar(prefill.pct, () => BLUE)} ${pctTxt}`, pctTxt],
			noSep: true,
		});
	}
	const { ram, vram } = strataMem(t.data);
	if (ram) {
		chips.push({
			tag: "strata-ram",
			v: [
				// plain text labels: no emoji or nerd-font glyph reads as well
				// as "RAM"/"VRAM" at a glance (and they stay monochrome like
				// the rest of the dim chip)
				// bold label so it reads as a label, values dim as before;
				// RAM cyan (house label color), VRAM yellow — distinct at a
				// glance. No GPU util %: it sits at ~0 or ~99 with nothing
				// in between, so it carries no information worth the width
				`${BOLD}${CYAN}RAM${RESET} ${DIM}${fmtGiB(ram.used)}/${fmtGiB(ram.total)}${RESET}`,
				`${BOLD}${CYAN}RAM${RESET} ${DIM}${fmtGiBS(ram.used)}/${fmtGiBS(ram.total)}${RESET}`,
				null,
			],
		});
	}
	if (vram) {
		chips.push({
			tag: "strata-vram",
			v: [
				`${BOLD}${YELLOW}VRAM${RESET} ${DIM}${fmtGiB(vram.used)}/${fmtGiB(vram.total)}${RESET}`,
				`${BOLD}${YELLOW}VRAM${RESET} ${DIM}${fmtGiBS(vram.used)}/${fmtGiBS(vram.total)}${RESET}`,
				null,
			],
		});
	}
	// the server's full model id (not the short pi-side alias) trails the line
	const modelId = strataModel(t.data);
	if (modelId) {
		const idChip = `${BOLD}${PURPLE}${modelId}${RESET}`;
		chips.push({
			tag: "strata-model",
			v: [idChip, truncateToWidth(idChip, 16, "…"), truncateToWidth(idChip, 10, "…")],
		});
	}
	return chips;
};

// Second footer line for OpenCode Go models: the plan's three
  // dollar-metered limit windows (rolling 5h, weekly, monthly) as ctx-style
  // bars, straight from the server's quota endpoint. The whole line carries
  // the routing toggle link, so clicking it still collapses.
  const goUsageLine = (): string => {
    const u = opencodeUsage();
    if (!u.data && !u.loading) return `${DIM}↳ OpenCode Go: usage unavailable${RESET}`;
    const windows: [keyof OpencodeUsage, string][] = [
      // same icons as the claude statusline's rate-limit meters
      ["rolling", "⌚ 5h"],
      ["weekly", "📅 wk"],
      ["monthly", `${moonEmoji()} mo`],
    ];
    const bits = windows.map(([key, label]) => {
      const w = u.data?.[key];
      const pct = w?.percent;
      if (typeof pct !== "number" || !Number.isFinite(pct)) {
        return `${DIM}${label} --%${RESET}`;
      }
      return meter(label, Math.round(pct), resetLabel(w?.resetsAt));
    });
    return `${DIM}↳ OpenCode Go${RESET} ${DIM}·${RESET} ` + bits.join(`${DIM} · ${RESET}`);
  };

  // Second footer line for Command Code models: the plan's two credit
  // windows (rolling 5h, weekly) as the same ctx-style bars, plus what is
  // left of the credit pool the plan draws from. Percentages are local
  // arithmetic on the server's used/cap pair — unlike the Go endpoint it
  // reports amounts, not percentages. Carries the same toggle link.
  const commandCodeUsageLine = (): string => {
    const u = commandcodeUsage();
    if (!u.data && !u.loading) return `${DIM}↳ Command Code: usage unavailable${RESET}`;
    const windowBit = (label: string, w: CommandcodeWindow | undefined): string => {
      const pct = w && w.cap > 0 ? (w.used / w.cap) * 100 : null;
      if (pct == null || !Number.isFinite(pct)) return `${DIM}${label} --%${RESET}`;
      return meter(label, Math.round(pct), resetLabel(w?.resetAt ?? undefined));
    };
    const bits: string[] = [
      windowBit("⌚ 5h", u.data?.fiveHour),
      windowBit("📅 wk", u.data?.weekly),
    ];
    const credits = u.data?.credits;
    if (credits) {
      // remaining + spent is the pool the billing period started from; the
      // remainder alone is the number that matters at a glance
      const left = `${YELLOW}$${credits.remaining.toFixed(2)}${RESET}`;
      const pool =
        credits.spent === undefined
          ? ""
          : ` of ${DIM}$${(credits.remaining + credits.spent).toFixed(2)}${RESET}`;
      bits.push(`💰 ${left}${pool} ${DIM}left${RESET}`);
    }
    const plan = u.data?.planId ? ` ${DIM}${u.data.planId}${RESET}` : "";
    return `${DIM}↳ Command Code${RESET}${plan} ${DIM}·${RESET} ` + bits.join(`${DIM} · ${RESET}`);
  };

  pi.registerCommand("statusbar", {
    description: "Toggle the statusline footer",
    handler: async (_args, ctx) => toggle(ctx),
  });

  // Animation window: from the moment a run starts until it fully settles
  // (including retries and queued follow-ups).
  pi.on("agent_start", async (_event, ctx) => {
    waiting = true;
    strataGeneratingSet(false);
    // a run is live: its first request against an unloaded model loads it
    strataRunLiveSet(true);
    turnStart = Date.now();
    elapsedMs = 0;
    samples = [];
    rate = null;
    turnTokens = 0;
    curMsgKey = null;
    msgStart = 0;
    msgCounted = 0;
    msgEst = 0;
    msgChars = 0;
    msgStreamStart = null;
    lastTokT = null;
    streamMs = 0;
    liveRead = 0;
    livePrompt = 0;
    frozen = { rate: null, ms: 0 };
    syncTimer(ctx);
  });

  pi.on("agent_settled", async (_event, ctx) => {
    waiting = false;
    strataGeneratingSet(false);
    strataRunLiveSet(false);
    // the run's last request is complete server-side now: snap the engine to
    // IDLE on this render instead of waiting for the poll to catch up
    strataSnapIdle();
    if (turnStart != null) elapsedMs = Date.now() - turnStart;
    turnStart = null;
    closeStreamingSpan();
    // turn average over time actually spent streaming (first token of each
    // message to its last), so TTFT/tool latency doesn't drag it down
    const avg =
      turnTokens > 0 && streamMs > 500 ? turnTokens / (streamMs / 1000) : null;
    frozen = { rate: avg, ms: elapsedMs };
    syncTimer(ctx);
  });

  // Track streamed output tokens for the tok/s meter. The partial message
  // on each update carries live usage.output; fall back to a ~4 chars/token
  // estimate when the provider doesn't stream usage.
  pi.on("message_update", async (event) => {
    if (!waiting || turnStart == null) return;
    // Tokens are streaming: the strata chip flips to GENERATING on this very
    // render instead of waiting for the next telemetry poll (which lags the
    // engine by up to its TTL — the read→generate gap on the status line).
    strataGeneratingSet(true);
    const now = Date.now();
    elapsedMs = now - turnStart;

    const msg = event.message as any;
    const raw = msg?.usage?.output ?? 0;
    const ev = (event as any).assistantMessageEvent;

    // live input-side usage for the cache hit meter (0 until the provider
    // reports it, which for most providers happens with the usage stream)
    const lu = msg?.usage;
    liveRead = lu?.cacheRead ?? 0;
    livePrompt = liveRead + (lu?.input ?? 0) + (lu?.cacheWrite ?? 0);

    // per-message accounting: usage.output is per assistant message and
    // can even decrease mid-stream with some providers, so track the
    // current message separately and keep the turn total monotonic
    const mid = msg?.responseId ?? msg?.timestamp ?? null;
    if (mid !== curMsgKey) {
      closeStreamingSpan();
      curMsgKey = mid;
      msgStart = turnTokens;
      msgCounted = 0;
      msgEst = 0;
      msgChars = 0;
    }
    if (raw > msgCounted) msgCounted = raw;
    if (ev?.type === "text_delta" || ev?.type === "thinking_delta") {
      // ~4 chars/token estimate for providers that don't stream usage.
      // Carry the remainder instead of rounding up per delta: token-by-token
      // streamers (strata sends one token per chunk) emit deltas of 1-8
      // chars, and ceil(len/4) counted every 5+ char delta as 2 tokens — a
      // systematic overestimate (~27% on reasoning streams).
      msgChars += ev.delta.length;
      msgEst += Math.floor(msgChars / 4);
      msgChars %= 4;
    }
    // real usage is authoritative when the provider reports it; the
    // char-based estimate only fills in when usage isn't streaming
    const cur = msgCounted > 0 ? msgCounted : msgEst;
    const cand = msgStart + cur;
    if (cand > turnTokens) {
      if (msgStreamStart == null) msgStreamStart = now; // first token
      lastTokT = now;
      turnTokens = cand;
      const last = samples[samples.length - 1];
      if (!last || turnTokens > last.tokens) samples.push({ t: now, tokens: turnTokens });
    }

    // rolling rate over the last RATE_WINDOW_MS (keep one baseline sample
    // just outside the window so short bursts still average). A baseline
    // much older than the window means a streaming gap (tool call, retry) —
    // drop it so the resumed rate isn't diluted across the dead time.
    while (samples.length > 2 && now - samples[1].t > RATE_WINDOW_MS) {
      samples.shift();
    }
    while (
      samples.length > 1 &&
      now - samples[0].t > RATE_WINDOW_MS + 2000
    ) {
      samples.shift();
    }
    if (samples.length >= 2) {
      const first = samples[0];
      const last = samples[samples.length - 1];
      const dt = (last.t - first.t) / 1000;
      if (dt >= 0.5) rate = (last.tokens - first.tokens) / dt;
    }

    // throttle redraws — message_update fires per delta
    if (now - lastTokRender > 100) {
      lastTokRender = now;
      tuiRef?.requestRender();
    }
  });

  // Redraw when the context window or spend changes after each response.
  // Zero the live cache-usage tracker: the completed message is about to be
  // persisted into the branch, so counting both would double it. Also settle
  // the turn's token count against the message's final usage.output: providers
  // that report usage only on the stream's last chunk (strata — pi requests
  // include_usage and the server sends it in a `choices: []` tail chunk that
  // pi-ai consumes without emitting an event) never surface it through
  // message_update, so this is the first moment the authoritative count
  // exists. It settles DOWN as well as up: the char estimate can overshoot on
  // dense text, and the monotonic within-message counter would keep the
  // inflated value for the rest of the turn.
  pi.on("message_end", async (event) => {
    const m = (event as any)?.message;
    if (m?.role === "assistant" && curMsgKey != null) {
      const mid = m?.responseId ?? m?.timestamp ?? null;
      const u = m?.usage?.output ?? 0;
      if (mid === curMsgKey && u > 0) turnTokens = msgStart + u;
    }
    liveRead = 0;
    livePrompt = 0;
    if (isExpanded()) ensureUsage(uiCtx);
    tuiRef?.requestRender();
  });

  // Refresh the effort label immediately when the level changes.
  pi.on("thinking_level_select", async (_event, ctx) => {
    tuiRef?.requestRender();
    syncTimer(ctx);
  });

  // Model switches may leave the endpoints cache pointing at the old model.
  // The background prefetch also needs the freshest model — the quota libs
  // gate on their own provider id, so pointing them at another model no-ops.
  pi.on("model_select", async (_event, ctx) => {
    uiCtx = ctx;
    syncStrataTimer();
    if (!isExpanded()) return;
    ensureEndpointData();
    tuiRef?.requestRender();
  });

  pi.on("session_start", async (_event, ctx) => {
    if (ctx.mode !== "tui") return;
    uiCtx = ctx;
    if (enabled) {
      // session switch with the footer already up (/new, /fork):
      // keep the prefetch warm
      startPrefetch(ctx);
      syncStrataTimer();
      return;
    }
    enabled = true;
    setFooter(ctx, true);
    startPrefetch(ctx);
    syncStrataTimer();
  });

  // The engine sits idle while the client runs a tool; the next streamed
  // token flips the strata chip back to GENERATING.
  pi.on("tool_execution_start", async () => {
    strataGeneratingSet(false);
    strataSnapIdle();
  });

  // The tool's result goes back to the model right after this: the next
  // request is on its way, so the chip reads READING on this very render.
  // The engine is guaranteed loaded here (it just streamed the tool call),
  // so this can't conflict with the UNLOADED/STARTING pair.
  pi.on("tool_execution_end", async () => {
    strataSnapReading();
  });

  pi.on("session_shutdown", async (_event, ctx) => {
    waiting = false;
    strataGeneratingSet(false);
    strataRunLiveSet(false);
    turnStart = null;
    syncTimer(ctx);
    stopPrefetch();
    if (strataTimer) {
      clearInterval(strataTimer);
      strataTimer = null;
    }
    tuiRef = null;
  });
}
