// Smoke test: drive the lib's tree state machine + renderers headlessly,
// mimicking what the extensions' event handlers do. Expected-order
// assertions for `├─`/`╰─` placement included (§6 step 1).
import {
	trackGroupToolCall,
	trackThoughtStart,
	closeBatch,
	groupMode,
	tickOpenBatch,
	batchHeaderAnimated,
	liveGroupHeaderLine,
	groupHeaderLine,
	readLanguage,
	readTextResult,
	resetToolGroups,
	scanToolGroupsFromHistory,
	toggleBatch,
	toggleTool,
	toggleThought,
	walkTree,
	webToolSlots,
	subagent,
	bash,
	codemode,
	edit,
	write,
	branchScope,
	forkBatchHeaderLine,
	forkThoughtConnector,
	forkThoughtGlyph,
	forkStaticLabel,
	noteThinkingTiming,
	resetTurnTokens,
	beginTurnMessage,
	noteStreamingCall,
	clearStreamingCalls,
	batchHasStreamingMembers,
	noteTurnDelta,
	noteTurnProviderOutput,
	settleTurnMessage,
	endTurnTokens,
	turnOutputTokens,
	formatTokens,
	armToolExpandGesture,
	noteToolExpandGesture,
	observeToolExpand,
	installTightSelfRows,
	handleActionUrl,
	linkWrap,
	wrapTreeText,
	enableLinkActions,
	disableLinkActions,
	base16Fg,
	base16Bg,
	setLiveThemeSource,
	shimmerFrame,
} from "./lib/custom-ui.ts";
import { Text, getCapabilities, setCapabilities } from "@earendil-works/pi-tui";
import { ToolExecutionComponent, AssistantMessageComponent, initTheme } from "@earendil-works/pi-coding-agent";
import { installThinkingFold } from "./lib/thinking-fold/index.ts";
import {
	formatThinkingSeconds,
	formatStreamingThinkingSeconds,
	installThinkingFoldPatch,
} from "./lib/thinking-fold/renderer.ts";
import { resolveConfiguredThinkingBehavior } from "./lib/thinking-fold/model-behaviors.ts";

const theme = {
	fg: (c, t) => `\x1b[44m[${c}]\x1b[0m${t}`,
	italic: (t) => `\x1b[3m${t}\x1b[0m`,
	bold: (t) => `\x1b[1m${t}\x1b[0m`,
};

// The tree-renderer API the fold consumes (direct lib exports now — the
// __piCustomUiTree globalThis channel died with the consolidation).
const tree = {
	branchScope,
	batchHeaderLine: forkBatchHeaderLine,
	linkWrap,
	thoughtGlyph: forkThoughtGlyph,
	thoughtConnector: forkThoughtConnector,
	staticLabel: forkStaticLabel,
};

// ── Tree state machine (live) ────────────────────────────────────
// A running batch auto-opens; its newest child auto-opens with the 16-line
// cap; earlier children render glance rows.
resetToolGroups();
if (batchHeaderAnimated()) throw new Error("no batch → no animated header");
trackGroupToolCall("t1");
if (!batchHeaderAnimated()) throw new Error("running batch → animated header (always)");
let m = groupMode("t1");
if (m.kind !== "child" || !m.first || !m.headerOpen || !m.running || !m.last || m.anchorHosted) {
	throw new Error(`solo running batch mode wrong: ${JSON.stringify(m)}`);
}
if (!m.outputOpen || m.cap !== 16) throw new Error(`newest child must auto-open capped: ${JSON.stringify(m)}`);
if (!tickOpenBatch()) throw new Error("tick should animate a running batch");

trackGroupToolCall("t2");
m = groupMode("t1");
if (m.outputOpen || m.cap !== undefined) throw new Error("earlier child must drop to glance");

if (m.last) throw new Error("earlier child must not be last");
if (m.count !== 2) throw new Error("header count must track batch size");
m = groupMode("t2");
if (!m.outputOpen || m.cap !== 16 || !m.last || m.first) throw new Error(`newest child wrong: ${JSON.stringify(m)}`);

// settle: header goes static-closed, children hidden; user-open persists
closeBatch();
if (batchHeaderAnimated()) throw new Error("settled batch → header static");
if (tickOpenBatch()) throw new Error("settled batch must not tick");
for (const id of ["t1", "t2"]) {
	m = groupMode(id);
	if (m.headerOpen || m.running || m.outputOpen) throw new Error(`settled child must default closed: ${id}`);
}
toggleBatch(0);
m = groupMode("t1");
if (!m.headerOpen || m.running) throw new Error("user toggle must open the settled header");
if (m.outputOpen) throw new Error("settled open header shows glance rows, not output");
toggleBatch(0);
if (groupMode("t1").headerOpen) throw new Error("second toggle must close the header");

// sticky collapse: a user collapse of a RUNNING batch wins over auto-open
trackGroupToolCall("t3");
m = groupMode("t3");
if (!m.headerOpen || !m.outputOpen) throw new Error("new running batch must auto-open");
toggleBatch(1); // user closes the running batch
m = groupMode("t3");
if (m.headerOpen || m.outputOpen) throw new Error("sticky collapse must hide the running batch");
trackGroupToolCall("t4"); // more work joins the sticky-closed batch
if (groupMode("t3").headerOpen || groupMode("t4").headerOpen) throw new Error("sticky must survive new children");
toggleBatch(1); // user re-opens
if (!groupMode("t3").headerOpen || !groupMode("t4").headerOpen) throw new Error("re-open must clear sticky");
closeBatch();

// toggleTool: explicit close of the auto-opened newest child must stick
// (closedTools beats the positional auto-open), explicit open persists.
trackGroupToolCall("k1");
toggleTool("k1");
if (groupMode("k1").outputOpen) throw new Error("explicit close must beat auto-open");
toggleTool("k1");
if (!groupMode("k1").outputOpen || groupMode("k1").cap !== undefined) throw new Error("explicit open must lift the cap");
closeBatch();
if (!groupMode("k1").outputOpen) throw new Error("user-opened child must persist after settle");
toggleTool("k1");
if (groupMode("k1").outputOpen) throw new Error("click must close the child");
resetToolGroups();

// ── nested calls never join the batch ───────────────────────────
// pi emits tool_execution_start for a codemode script's nested calls too
// (parentToolCallId set, id `<parent>/<n>`), even though they never get a
// transcript row. Treating them as batch members made the parent batch
// announce "Ran 4 tool calls" for ONE call, demoted the visible row out of the
// newest-child slot (no auto-open → one-line glance while running, `├─`
// instead of `╰─`) and left invisible ids as the batch's last child.
resetToolGroups();
trackGroupToolCall("outer");
trackGroupToolCall("outer/1", "outer");
trackGroupToolCall("outer/2", "outer");
m = groupMode("outer");
if (m.count !== 1) throw new Error(`nested calls must not join the batch: count ${m.count}`);
if (!m.last || !m.outputOpen || m.cap !== 16) {
	throw new Error(`nested calls must not demote the parent row: ${JSON.stringify(m)}`);
}
resetToolGroups();
console.log("OK-NESTED-CALLS");

// ── Thought branches & anchor (live) ───────────────────────────
// Fresh thinking (no batch) is standalone; when the batch opens it anchors,
// and the run joins as first children in order (§2.3).
resetToolGroups();
trackThoughtStart(1000);
let scope = tree.branchScope(1000);
if (scope.kind !== "standalone" || scope.contentOpen) throw new Error(`fresh think must be standalone: ${JSON.stringify(scope)}`);
trackGroupToolCall("a1"); // the tool call anchors the pending think
scope = tree.branchScope(1000);
if (scope.kind !== "anchor" || !scope.headerOpen || scope.last || !scope.running || scope.count !== 1) {
	throw new Error(`anchored think scope wrong: ${JSON.stringify(scope)}`);
}
m = groupMode("a1");
if (!m.anchorHosted || !m.first) throw new Error("anchor batch: first tool must not host the header");
if (m.kind !== "child" || !m.last) throw new Error("solo tool after anchor think must be last child");

// interleaved thinking mid-batch joins as a later branch (chronological)
trackThoughtStart(1001);
scope = tree.branchScope(1001);
if (scope.kind !== "branch" || scope.headerOpen === false || !scope.last) {
	throw new Error(`mid-batch think must be the last branch: ${JSON.stringify(scope)}`);
}
trackGroupToolCall("a2"); // grows the batch: previous children re-glyph
scope = tree.branchScope(1001);
if (scope.last) throw new Error("previous last child must lose the corner when the batch grows");
scope = tree.branchScope(1000);
if (scope.kind !== "anchor" || scope.last) throw new Error("anchor must stay a non-last child");

// depth-3 thought toggle (settled: the timing below marks 1001 completed,
// so the click takes the persistent openThoughts path, not the stream one)
noteThinkingTiming(1001, { startedAt: 1001, completedAt: 17501 });
toggleThought(1001);
if (!tree.branchScope(1001).contentOpen) throw new Error("thought toggle must open the branch");
toggleThought(1001);
if (tree.branchScope(1001).contentOpen) throw new Error("thought toggle must close the branch");

// header thought total: sum of the batch's branches (durations from the fork)
noteThinkingTiming(1000, { startedAt: 1000, completedAt: 31000 }); // 30s
noteThinkingTiming(1001, { startedAt: 1001, completedAt: 17501 }); // 16.5s
const anchorHeader = tree.batchHeaderLine(0);
if (!anchorHeader.includes("46s") || anchorHeader.includes("Thought for")) {
	// running header: whole-second live timer, present tense (no "Thought for")
	throw new Error(`anchor header must sum branch durations: ${JSON.stringify(anchorHeader)}`);
}
if (anchorHeader.includes("▸") || !anchorHeader.includes("2 tool calls")) {
	throw new Error("running header must show the live count");
}
closeBatch();
const settledHeader = tree.batchHeaderLine(0);
if (settledHeader.includes("▾") || !settledHeader.includes("▸")) throw new Error("settled closed header must show ▸");
if (!settledHeader.includes("Thought for 46.5s")) throw new Error(`settled header must sum branch durations: ${JSON.stringify(settledHeader)}`);
if (!settledHeader.includes("Ran 2 tool calls")) throw new Error("settled header lost its tool count");
resetToolGroups();

// ── Streaming thought click: persistent expand + follow mode ──
// Clicking a STREAMING thought expands it in full (like a tool call row) via
// streamOpen, which PERSISTS into the settled row. The click also arms the
// streamExpand follow mode: every following reasoning block streams full
// until the next streaming click disarms it — but followed blocks settle to
// the default fold. Distinct from ctrl+t: no per-node walk, and settled
// rows keep the default depth-3 flags.
resetToolGroups();
trackThoughtStart(3000); // standalone streaming thought (pending anchor run)
noteThinkingTiming(3000, { startedAt: 3000 }); // no completedAt → streaming
handleActionUrl("pi-action://node/thought/3000");
if (!tree.branchScope(3000).contentOpen) throw new Error("streaming click must expand the thought");
trackGroupToolCall("sq1"); // next tool call: the thought anchors the new batch
if (!tree.branchScope(3000).contentOpen) throw new Error("stream click must persist across new content");
noteThinkingTiming(3000, { startedAt: 3000, completedAt: 4000 });
toggleBatch(0); // open the settled anchor header
if (!tree.branchScope(3000).contentOpen) throw new Error("clicked thought must stay open once settled");
closeBatch();
resetToolGroups();

// the streaming click is a toggle, and the follow mode covers future blocks
resetToolGroups();
trackThoughtStart(3100);
noteThinkingTiming(3100, { startedAt: 3100 });
handleActionUrl("pi-action://node/thought/3100");
handleActionUrl("pi-action://node/thought/3100");
if (tree.branchScope(3100).contentOpen) throw new Error("second streaming click must collapse back to preview");
trackGroupToolCall("sq2"); // the thought joins the running batch as a branch
handleActionUrl("pi-action://node/thought/3100");
if (!tree.branchScope(3100).contentOpen) throw new Error("streaming branch click must expand");
trackThoughtStart(3200); // a following thought, never clicked itself
noteThinkingTiming(3200, { startedAt: 3200 });
if (!tree.branchScope(3200).contentOpen) throw new Error("follow mode must stream following thoughts full without a click");
closeBatch(); // visible text / user message / agent_end: mode survives
if (!tree.branchScope(3100).contentOpen) throw new Error("clicked branch must stay open across batch close");
noteThinkingTiming(3200, { startedAt: 3200, completedAt: 3300 });
if (tree.branchScope(3200).contentOpen) throw new Error("follow mode must not persist a followed block into settle");
// settled click semantics untouched
handleActionUrl("pi-action://node/thought/3200");
if (!tree.branchScope(3200).contentOpen) throw new Error("settled toggle must still open");
handleActionUrl("pi-action://node/thought/3200");
if (tree.branchScope(3200).contentOpen) throw new Error("settled toggle must still close");
resetToolGroups();

// ── ctrl+o walk: expand/collapse every node ─────────────────────
resetToolGroups();
trackGroupToolCall("c1"); trackGroupToolCall("c2"); trackThoughtStart(2000); trackGroupToolCall("c3");
closeBatch();
walkTree(true);
for (const id of ["c1", "c2", "c3"]) {
	const mm = groupMode(id);
	if (!mm.headerOpen || !mm.outputOpen) throw new Error(`ctrl+o expand must open ${id}`);
}
if (!tree.branchScope(2000).headerOpen || !tree.branchScope(2000).contentOpen) {
	throw new Error("ctrl+o expand must open thinking branches");
}
walkTree(false);
for (const id of ["c1", "c2", "c3"]) {
	const mm = groupMode(id);
	if (mm.headerOpen || mm.outputOpen) throw new Error(`ctrl+o collapse must close ${id}`);
}
if (tree.branchScope(2000).contentOpen) throw new Error("ctrl+o collapse must close thinking");

// ctrl+o: the tree follows pi's documented `ctx.ui.getToolsExpanded()`. The
// input listener runs BEFORE pi's editor action, so the lib reads the flag
// once at listener time and once on the next tick — only a DIFFERENCE is a
// gesture. No ToolExecutionComponent prototype patch is installed here.
const tick = () => new Promise((resolve) => setTimeout(resolve, 0));
let piExpanded = false;
let pressCtrlO = () => {};
{
	const proto = ToolExecutionComponent.prototype;
	const fake = { expanded: false, updateDisplay() {} };
	// A mouse click on a row (pi's per-row MouseRegion) flips only that row:
	// the tree must never move without a keypress.
	proto.setExpanded.call(fake, true);
	if (groupMode("c1").headerOpen) throw new Error("a row setExpanded must never walk the tree");
	// the real listener wiring: a fake ctx captures the handler it registers
	let keyHandler;
	armToolExpandGesture({
		mode: "tui",
		ui: {
			onTerminalInput: (handler) => {
				keyHandler = handler;
				return () => {};
			},
			getToolsExpanded: () => piExpanded,
		},
	});
	if (typeof keyHandler !== "function") throw new Error("armToolExpandGesture must register a terminal input listener");
	if (Object.getOwnPropertySymbols(proto).includes(Symbol.for("pi-custom-ui/tool-expand-walk"))) {
		throw new Error("a pi with getToolsExpanded must not patch ToolExecutionComponent");
	}
	// `app.tools.expand` is pi's binding, which a bare node process does not
	// have — drive the step the listener calls (its key matching is the same
	// pattern as the fold's ctrl+t listener, exercised in the real TUI)
	pressCtrlO = () => observeToolExpand(() => piExpanded);
	// A press pi did not act on leaves the flag unchanged and the tree alone
	// (this is the vanished-batch guard: an unchanged flag must not collapse a
	// running batch).
	walkTree(true);
	pressCtrlO();
	await tick();
	if (!groupMode("c1").headerOpen) throw new Error("an unchanged flag must not walk the tree");
	walkTree(false);
	// Real order: the listener runs first (reads the OLD flag), then pi's
	// editor action flips it, then the deferred read sees the change. The walk
	// must not apply at listener time.
	pressCtrlO();
	if (groupMode("c1").headerOpen) throw new Error("the walk must be deferred to the next tick");
	piExpanded = true;
	await tick();
	if (!groupMode("c1").headerOpen) throw new Error("ctrl+o must walk the tree open");
	pressCtrlO();
	piExpanded = false;
	await tick();
	if (groupMode("c1").headerOpen) throw new Error("ctrl+o must walk the tree closed");
}

// Legacy path: a pi without `getToolsExpanded` keeps the per-row observer,
// armed by the same keypress. Feature detection picks it at arm time.
{
	const proto = ToolExecutionComponent.prototype;
	const fake = { expanded: false, updateDisplay() {} };
	proto.setExpanded.call(fake, true);
	if (groupMode("c1").headerOpen) throw new Error("unarmed setExpanded must not walk the tree");
	let legacyKeyHandler;
	armToolExpandGesture({
		mode: "tui",
		ui: {
			onTerminalInput: (handler) => {
				legacyKeyHandler = handler;
				return () => {};
			},
		},
	});
	if (typeof legacyKeyHandler !== "function") throw new Error("legacy arm must register a terminal input listener");
	if (!Object.getOwnPropertySymbols(proto).includes(Symbol.for("pi-custom-ui/tool-expand-walk"))) {
		throw new Error("a pi without getToolsExpanded must install the legacy observer");
	}
	noteToolExpandGesture();
	proto.setExpanded.call(fake, true);
	if (!groupMode("c1").headerOpen) throw new Error("legacy ctrl+o must walk the tree open");
	noteToolExpandGesture();
	proto.setExpanded.call(fake, false);
	if (groupMode("c1").headerOpen) throw new Error("legacy ctrl+o must walk the tree closed");
	// the arm disarms after the input tick — a stuck arm would let row clicks
	// walk the whole tree again
	await tick();
	proto.setExpanded.call(fake, true);
	if (groupMode("c1").headerOpen) throw new Error("the legacy expand gesture must disarm after one tick");
}
resetToolGroups();

// Framing-blank strip (prototype replacement for the old pkgs/alias.nix
// postFixup sed): a self-shell row must never START with a blank line —
// whether the dist still pushes its framing blank or not (both must render
// identically); image-spacer rows and non-self shells pass through untouched.
installTightSelfRows();
{
	const proto = ToolExecutionComponent.prototype;
	const selfRow = (imageComponents = []) => ({
		hideComponent: false,
		hasRendererDefinition: () => true,
		getRenderShell: () => "self",
		selfRenderContainer: { render: () => ["glance row"] },
		imageComponents,
		imageSpacers: [],
		// Pi-Bolt's ToolExecutionComponent implements renderShared() and inherits
		// Container.render(), which delegates to it. Mirror the framing blank that
		// joins a self shell so the strip under test is actually exercised;
		// older pi leaves this unused.
		renderShared: () => (imageComponents.length ? ["", "glance row", "IMG"] : ["", "glance row"]),
	});
	let out = proto.render.call(selfRow(), 80);
	if (out[0] !== "glance row" || out.length !== 1) {
		throw new Error(`self-shell row must not start blank: ${JSON.stringify(out)}`);
	}
	// Image rows keep whatever blanks their spacer lines contribute.
	out = proto.render.call(selfRow([{ render: () => ["IMG"] }]), 80);
	if (out[0] !== "glance row" || !out.includes("IMG")) {
		throw new Error(`image row must render content then image: ${JSON.stringify(out)}`);
	}
	// Non-self shells pass through untouched (Container.render on the fake).
	out = proto.render.call(
		{
			hideComponent: false,
			hasRendererDefinition: () => true,
			getRenderShell: () => "default",
			children: [],
			// Pi-Bolt's Container.render() delegates to renderShared(); a plain
			// fake needs it, older Container.render ignores it.
			renderShared: () => [],
		},
		80,
	);
	if (out.length !== 0) throw new Error(`default shell must pass through: ${JSON.stringify(out)}`);
	// 0.85's per-row click MouseRegion is stripped for self-shell rows (the
	// tree owns expansion; an uncovered cell must fall through to selection),
	// while foreign/default rows keep pi's native click-to-expand
	const regionTarget = { render: () => ["row"] };
	if (proto.createResultRegion.call(selfRow(), regionTarget) !== regionTarget) {
		throw new Error("self-shell rows must not be wrapped in pi's click MouseRegion");
	}
	if (
		proto.createResultRegion.call(
			{ hasRendererDefinition: () => false, getRenderShell: () => "default" },
			regionTarget,
		) === regionTarget
	) {
		throw new Error("default-shell rows must keep pi's result region");
	}
}

// A ctrl+o that leaves pi's flag unchanged must NOT close a running batch —
// the vanished-batch bug, re-expressed for the getToolsExpanded path.
resetToolGroups();
trackGroupToolCall("z1"); trackGroupToolCall("z2");
piExpanded = false;
{
	pressCtrlO();
	await tick();
	if (!groupMode("z1").headerOpen) throw new Error("unchanged flag must not close the running batch");
	if (!groupMode("z2").outputOpen) throw new Error("unchanged flag must not collapse children");
	pressCtrlO();
	piExpanded = true;
	await tick();
	if (!groupMode("z1").headerOpen || !groupMode("z1").outputOpen) throw new Error("ctrl+o expand must walk both open");
	pressCtrlO();
	piExpanded = false;
	await tick();
	if (groupMode("z1").headerOpen || groupMode("z1").outputOpen) throw new Error("ctrl+o collapse must walk both closed");
}
resetToolGroups();

// ── Scan from history (restore path mirrors the live rules) ─────
// leading run → anchor; interleaved think → branch; user message closes;
// narration breaks the run; narrated messages join the preceding batch.
resetToolGroups();
scanToolGroupsFromHistory([
	{ type: "message", message: { role: "assistant", timestamp: 10, content: [{ type: "thinking", thinking: "a" }] } },
	{ type: "message", message: { role: "assistant", timestamp: 11, content: [{ type: "thinking", thinking: "b" }] } },
	{ type: "message", message: { role: "assistant", timestamp: 12, content: [{ type: "toolCall", id: "r1", name: "bash" }] } },
	{ type: "message", message: { role: "assistant", timestamp: 13, content: [{ type: "thinking", thinking: "c" }] } },
	{ type: "message", message: { role: "assistant", timestamp: 14, content: [{ type: "toolCall", id: "r2", name: "bash" }] } },
	{ type: "message", message: { role: "user", content: "go on" } },
	{ type: "message", message: { role: "assistant", timestamp: 15, content: [{ type: "thinking", thinking: "d" }] } },
	{ type: "message", message: { role: "assistant", timestamp: 16, content: [{ type: "toolCall", id: "r3", name: "read" }] } },
]);
if (tree.branchScope(10).kind !== "anchor") throw new Error("first leading think must anchor batch 0");
if (tree.branchScope(11).kind !== "branch") throw new Error("second leading think must be a branch");
if (tree.branchScope(11).last) throw new Error("branch 11 must have following siblings");
if (tree.branchScope(13).kind !== "branch") throw new Error("interleaved think must join the batch");
m = groupMode("r1");
if (!m.anchorHosted || !m.first) throw new Error("r1 must be the anchor batch's first tool");
m = groupMode("r2");
if (m.batchIndex !== 0 || !m.last) throw new Error("r2 must close batch 0's child list");
if (tree.branchScope(15).kind !== "anchor" || tree.branchScope(15).batchIndex !== 1) {
	throw new Error("post-user think must anchor the next batch");
}
if (groupMode("r3").batchIndex !== 1) throw new Error("r3 must live in batch 1");

// narration between think and tools breaks the run: the think stays standalone
resetToolGroups();
scanToolGroupsFromHistory([
	{ type: "message", message: { role: "assistant", timestamp: 20, content: [{ type: "thinking", thinking: "x" }] } },
	{ type: "message", message: { role: "assistant", timestamp: 21, content: [{ type: "text", text: "narration" }] } },
	{ type: "message", message: { role: "assistant", timestamp: 22, content: [{ type: "toolCall", id: "n1" }] } },
]);
if (tree.branchScope(20).kind !== "standalone") throw new Error("think before narration must stay standalone");
m = groupMode("n1");
if (m.anchorHosted) throw new Error("bare batch must not claim an anchor");
if (!m.first) throw new Error("bare batch header rides the first tool");

// narrated messages (think → text → toolCall): the thinking streamed under
// the preceding batch → branch there; the text closes it; the tool opens a
// bare batch (no double-count)
resetToolGroups();
scanToolGroupsFromHistory([
	{ type: "message", message: { role: "assistant", timestamp: 30, content: [{ type: "toolCall", id: "q1", name: "bash" }] } },
	{ type: "message", message: { role: "assistant", timestamp: 31, content: [{ type: "thinking", thinking: "hmm" }, { type: "text", text: "narration" }, { type: "toolCall", id: "q2", name: "web_search" }] } },
]);
scope = tree.branchScope(31);
if (scope.kind !== "branch" || scope.batchIndex !== 0) throw new Error(`narrated think must join the preceding batch: ${JSON.stringify(scope)}`);
if (!scope.headerOpen) throw new Error("a settled solo header must stay open");
m = groupMode("q2");
if (m.batchIndex !== 1 || m.anchorHosted) throw new Error("narrated message's tool must open a bare batch");

// a solo tree carrying a reasoning block auto-expands too: auto-open is
// uniform (the "no reasoning" clause belongs to the header-CLICK rule, not
// to auto-open)
resetToolGroups();
trackThoughtStart(700); trackGroupToolCall("st1");
m = groupMode("st1");
if (m.kind !== "child" || !m.running) throw new Error(`anchor solo mode wrong: ${JSON.stringify(m)}`);
if (!m.outputOpen || m.cap !== 16) throw new Error("1 tool + 1 reasoning must auto-expand like any running newest child");
resetToolGroups();
trackGroupToolCall("st2");
if (!groupMode("st2").outputOpen) throw new Error("bare 1-tool tree must auto-expand");
resetToolGroups();
console.log("OK-TREE-STATE");

// ── Renderer grammar: glyphs, connectors, header carriers ────────
// strip the mock theme's [color] tags + SGR so literal substrings match
const plainRow = (c) => {
	const r = typeof c?.render === "function" ? c.render(100) : c;
	return (Array.isArray(r) ? r : [r]).join("\n")
		.replace(/\x1b\[[0-?]*[ -/]*[@-~]/g, "")
		.replace(/\x1b\]8;;[^\x1b]*\x1b\\/g, "")
		.replace(/\[[a-zA-Z]+\]/g, "");
};
const kctx = (id, extra = {}) => ({ toolCallId: id, state: {}, args: {}, expanded: false, isError: false, isPartial: true, invalidate: () => {}, ...extra });
// The suite is fully synchronous until its first await, so every deferred
// repaint the lib scheduled (setTimeout 0) is queued and drains in one burst
// there — and the repaint chain is NESTED (invalidate → setTimeout →
// re-render), so a fixed sleep can expire before the second hop runs. Poll
// for the expected state instead (the old `await setTimeout(10)` flaked).
async function waitFor(what, predicate, detail, timeoutMs = 2000) {
	const deadline = Date.now() + timeoutMs;
	for (;;) {
		if (predicate()) return;
		if (Date.now() > deadline) throw new Error(`${what} (timed out): ${detail?.() ?? ""}`);
		await new Promise((r) => setTimeout(r, 5));
	}
}
const stripSgr = (s) => s.replace(/\x1b\[[0-?]*[ -/]*[@-~]/g, "").replace(/\x1b\]8;;[^\x1b]*\x1b\\/g, "");
const callOf = (id) => plainRow(bash.renderCall({ command: "echo hi" }, theme, kctx(id, { args: { command: "echo hi" } })));
const resultOf = (id, text = "out\nout2", extra = {}) =>
	plainRow(bash.renderResult({ content: [{ type: "text", text }] }, { expanded: false, isPartial: false }, theme, kctx(id, { args: { command: "echo hi" }, ...extra })));

// a settled SOLO batch (exactly one tool call) does not collapse: header,
// call row and output (under the 16-line live cap) stay on screen — only
// thought branches stay collapsed
trackGroupToolCall("g1", undefined, "bash"); closeBatch();
let row = callOf("g1");
if (!row.includes("▾ Ran 1 tool call")) throw new Error(`settled solo header must stay open: ${JSON.stringify(row)}`);
if (row.includes("to expand")) throw new Error("settled headers carry no hint suffix");
row = resultOf("g1");
if (!row.includes("out") || !row.includes("out2")) throw new Error(`settled solo call must stay expanded: ${JSON.stringify(row)}`);
if (row.includes("├") || row.includes("│")) throw new Error("last child has no connector");
// a user collapse still wins: the header folds the whole tree away
toggleBatch(0);
row = callOf("g1");
if (!row.includes("▸ Ran 1 tool call") || row.includes("Bash(")) throw new Error(`collapsed header must replace the call line: ${JSON.stringify(row)}`);
if (resultOf("g1").length !== 0) throw new Error("hidden child must render nothing");
// re-open: header + call row + output (deliberate open lifts the cap)
toggleBatch(0);
row = callOf("g1");
if (!row.includes("▾ Ran 1 tool call") || !row.includes("Bash(echo hi)")) throw new Error(`solo open must show the call row: ${JSON.stringify(row)}`);
row = resultOf("g1");
if (!row.includes("out") || !row.includes("out2")) throw new Error("solo header click must open the inner output");
if (row.includes("├") || row.includes("│")) throw new Error("last child has no connector");
// close the child again: the call row folds away, the glance remains
// (╰─ corner for the last child)
toggleTool("g1");
row = resultOf("g1");
if (!row.includes("╰─ Bash(echo hi)") || !row.includes("2 lines")) throw new Error(`last-child glance needs the corner: ${JSON.stringify(row)}`);
if (row.includes("├") || row.includes("│")) throw new Error("last child has no connector");

// a settled SOLO batch stays expanded only for a READING tool
// (SOLO_EXPANDED_TOOLS: bash/write/read/edit/ls/find/grep). A glance-only
// tool has nothing below its one line, so it settles closed like any other
// batch; a call whose tool name is unknown takes the same closed path
// instead of guessing (the history scan records restored names).
resetToolGroups();
trackGroupToolCall("w1", undefined, "web_search"); closeBatch();
m = groupMode("w1");
if (m.headerOpen || m.outputOpen) throw new Error(`non-reading solo tool must settle closed: ${JSON.stringify(m)}`);
resetToolGroups();
for (const name of ["bash", "write", "read", "edit", "ls", "find", "grep"]) {
	trackGroupToolCall(`s_${name}`, undefined, name);
	closeBatch();
	m = groupMode(`s_${name}`);
	if (!m.headerOpen) throw new Error(`reading tool ${name} must keep its solo header open: ${JSON.stringify(m)}`);
	// edit's output starts expanded only via the header diffstat click
	if (name !== "edit" && (!m.outputOpen || m.cap !== 16)) {
		throw new Error(`reading tool ${name} must keep its output open, capped: ${JSON.stringify(m)}`);
	}
	resetToolGroups();
}
trackGroupToolCall("w2"); closeBatch();
if (groupMode("w2").headerOpen) throw new Error("unknown tool name must settle closed, not expanded");

// mid-list children: ├─ labels; an expanded mid-list child's output carries
// the through-connector `│` linking its corner past its content
resetToolGroups();
trackGroupToolCall("g1"); trackGroupToolCall("g2");
if (!callOf("g1").includes("2 tool calls")) throw new Error("running header carrier must show the live header");
if (!resultOf("g1").includes(" ├─ Bash(echo hi)")) throw new Error(`mid-list glance needs ├─ under the triangle: ${JSON.stringify(resultOf("g1"))}`);
if (!stripSgr(resultOf("g1")).startsWith(" ├─")) throw new Error("child glyph must sit one column in (triangle alignment)");
toggleTool("g1"); // expand a mid-list child
if (!callOf("g1").includes("├─")) throw new Error("expanded mid-list call row wrong");
row = resultOf("g1");
if (!/│\s+out/.test(row)) throw new Error(`expanded mid-list output needs the through-connector: ${JSON.stringify(row)}`);
if (!groupMode("g2").outputOpen || !groupMode("g2").last) throw new Error("newest running child must be auto-open and last");

// §5: terminal-width wrapping must never break the left rail — long output
// lines and full call arguments wrap at width − prefix, with the connector
// on EVERY continuation (PrefixedText, not Text's full-width wrap).
// (g1 is still mid-list-open from the assertions above.)
const longLine = "x".repeat(300);
const wrapCtx = kctx("g1", { args: { command: longLine } });
const outBlock = bash.renderResult({ content: [{ type: "text", text: longLine }] }, { expanded: false, isPartial: false }, theme, wrapCtx);
const outLines = outBlock.render(40);
if (outLines.length < 2) throw new Error("long output must wrap at narrow widths");
for (const line of outLines) {
	if (!stripSgr(line).startsWith(" │")) throw new Error(`wrapped output lost the rail: ${JSON.stringify(stripSgr(line))}`);
}

const argBlock = bash.renderCall({ command: longLine }, theme, wrapCtx);
const argLines = argBlock.render(40);
// the first child's call slot carries the header line above the call row
const callStart = argLines.findIndex((l) => stripSgr(l).startsWith(" ├─"));
if (callStart === -1) throw new Error("call row missing: " + JSON.stringify(argLines.map(stripSgr)));
for (const line of argLines.slice(callStart + 1)) {
	if (!stripSgr(line).startsWith(" │")) throw new Error(`wrapped arg continuation lost the rail: ${JSON.stringify(stripSgr(line))}`);
}
// multi-line commands (heredoc-style): ONE glyph for the whole call row —
// hard newlines continue with the connector, never a glyph per line
const multi = "cd ~/files/nix-config\necho one\necho two";
const multiBlock = bash.renderCall({ command: multi }, theme, wrapCtx);
const multiLines = multiBlock.render(100).map(stripSgr);
const glyphs = multiLines.filter((l) => /^ [├╰]─/.test(l)).length;
if (glyphs !== 1) throw new Error(`multi-line command must render exactly one glyph, got ${glyphs}: ${JSON.stringify(multiLines)}`);
const glyphIdx = multiLines.findIndex((l) => /^ [├╰]─/.test(l));
for (const line of multiLines.slice(glyphIdx + 1)) {
	if (!line.startsWith(" │")) throw new Error(`multi-line command continuation lost the rail: ${JSON.stringify(line)}`);
}
closeBatch();
resetToolGroups();

// the LAST child's wrapped output keeps the tree's no-rail rule: bare
// space indent under ╰─ (the corner already turned)
resetToolGroups();
trackGroupToolCall("lc1", undefined, "bash"); closeBatch();
// (a settled solo batch is expanded by default — no click needed)
const lcCtx = kctx("lc1", { args: { command: longLine } });
const lcBlock = bash.renderResult({ content: [{ type: "text", text: longLine }] }, { expanded: false, isPartial: false }, theme, lcCtx);
const lcLines = lcBlock.render(40).map(stripSgr).filter((l) => l.trim());
if (lcLines.length < 2) throw new Error("last child long output must wrap");
for (const line of lcLines) {
	if (stripSgr(line).includes("│")) throw new Error(`last-child output must not carry the rail: ${JSON.stringify(stripSgr(line))}`);
}
resetToolGroups();

// thinking-anchored batch: the first tool row must NOT host the header
trackThoughtStart(9000);
trackGroupToolCall("g3", undefined, "bash");
if (callOf("g3").includes("Ran 1 tool call")) throw new Error("anchor batch: header belongs to the think row, not the tool");
if (!callOf("g3").includes("Bash(echo hi)")) throw new Error("anchor batch tool still renders its call row");
closeBatch();
resetToolGroups();

// solo-with-thought running tool: the call row stays visible while
// streaming and the partial output streams in beside it (auto-open now
// applies to every running newest child) — it must not duplicate the call
// row as a second glance line
trackThoughtStart(9500);
trackGroupToolCall("g4");
if (!callOf("g4").includes("Bash(echo hi)")) throw new Error("partial tool call row must stay visible (solo-with-thought)");
const partialOut = plainRow(bash.renderResult({ content: [{ type: "text", text: "out" }] }, { expanded: false, isPartial: true }, theme, kctx("g4", { args: { command: "echo hi" } })));
if (partialOut.includes("Bash(") || partialOut.includes("Running")) throw new Error(`partial output must not duplicate the call row as a glance: ${JSON.stringify(partialOut)}`);
if (!partialOut.includes("out")) throw new Error(`partial output must stream while auto-opened: ${JSON.stringify(partialOut)}`);
closeBatch();
resetToolGroups();

// ── Unification contract (custom-ui ↔ thinking-fold) ─────────────
const anim = globalThis.__piCustomUiAnim;
if (!anim) throw new Error("lib must publish __piCustomUiAnim");
if (typeof anim.frame !== "number") throw new Error("anim.frame missing");

// batchOpen tracks the tree state machine
resetToolGroups();
if (anim.batchOpen !== false) throw new Error("batchOpen must start false");
trackGroupToolCall("u1");
if (anim.batchOpen !== true) throw new Error("batchOpen must be true while a batch runs");
closeBatch();
if (anim.batchOpen !== false) throw new Error("batchOpen must clear on settle");

// batchHeaderAnimated: every running batch shows the live header (its
// spinner owns the one-spinner rule), settled batches none.
resetToolGroups();
trackGroupToolCall("h1"); trackGroupToolCall("h2");
if (!batchHeaderAnimated()) throw new Error("running batch → animated header");
closeBatch();
if (batchHeaderAnimated()) throw new Error("settled batch → static header");

// fork channel helpers: glyphs + connectors in the muted register
if (!tree.thoughtGlyph(true).includes("╰─") || !tree.thoughtGlyph(false).includes("├─")) {
	throw new Error("thought glyphs wrong");
}
if (tree.thoughtConnector(true) !== "    ") throw new Error("last child content must indent 4 spaces");
// child glyphs sit one column in — directly under the header triangle
if (tree.thoughtGlyph(false).startsWith("├")) throw new Error("child glyphs must start at the triangle's column (1 leading space)");
if (!tree.thoughtConnector(false).includes("│")) throw new Error("mid-list child content needs the through-connector");
if (!tree.staticLabel("Thinking… 3s").includes("Thinking… 3s")) throw new Error("static label passthrough broken");

// header URL: the whole header row is one click target
resetToolGroups();
trackGroupToolCall("hu1"); trackGroupToolCall("hu2");
const liveUrl = liveGroupHeaderLine(theme, 2, 1200, 0, 0, 0);
if (liveUrl.includes("to expand")) throw new Error("live header carries no hint suffix");
if (!liveUrl.includes("2 tool calls")) throw new Error("live header lost its info segments");
closeBatch();
resetToolGroups();

// shared clock: wall-clock derived — frame advances with time, not ticks
const sleep = (ms) => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
const f0 = anim.frame;
sleep(170);
if (anim.frame <= f0) throw new Error("frame must advance with wall clock");

const label = anim.streamingLabel("2s", true, "  (ctrl+t to expand)", 12345);
if (!/38;2;\d+;\d+;\d+m/.test(label)) throw new Error("streamingLabel missing truecolor shimmer");
if (!label.includes("2s")) throw new Error("streamingLabel missing seconds");
if (!label.includes("ctrl+t")) throw new Error("streamingLabel missing expand suffix");
if (!/^\x1b\[38;2;/.test(label)) throw new Error("streamingLabel must open with the accent spinner SGR");
// seconds "0s" path + no-expand path
if (!anim.streamingLabel("0s", false, "  (ctrl+t to expand)", 1).includes("0s")) {
	throw new Error("streamingLabel zero-seconds path broken");
}
// spinner varies with seed across the dots family
const spinnerOf = (s) =>
	anim.streamingLabel("1s", false, "", s).match(/\x1b\[38;2;\d+;\d+;\d+m([^\x1b]*)\x1b\[39m/)[1];
const seen = new Set([spinnerOf(0), spinnerOf(1), spinnerOf(2), spinnerOf(3), spinnerOf(4)]);
if (seen.size < 2) throw new Error("spinner seed variation broken");
// in-progress dot: dotsCircle frames are exactly 2 cells (spaces are
// anti-wiggle padding), accent SGR, animates per frame
const visible = (dot) => dot.replace(/\x1b\[[0-?]*[ -/]*[@-~]/g, "");
const dot0 = anim.inProgressDot();
sleep(170);
const dot1 = anim.inProgressDot();
for (const dot of [dot0, dot1]) {
	const v = visible(dot);
	if ([...v].length !== 2) throw new Error(`dot must be exactly 2 cells, got ${JSON.stringify(v)}`);
	if (!/38;2;\d+;\d+;\d+m/.test(dot)) throw new Error("dot missing accent SGR");
	if (!dot.endsWith("\x1b[39m")) throw new Error("dot missing SGR reset");
}
if (dot0 === dot1) throw new Error("in-progress dot must animate with frame");
console.log("ANIM API OK; label:", JSON.stringify(label));
console.log("OK-UNIFICATION");

// ── Live turn token readout ──────────────────────────────────────
// Tracker state machine: settled total + in-flight estimate (max of the
// partial's cumulative provider usage and chars/4 of streamed deltas).
endTurnTokens();
if (turnOutputTokens() !== undefined) throw new Error("tokens must be hidden without an active turn");
resetTurnTokens();
if (turnOutputTokens() !== 0) throw new Error("fresh turn must start at 0");
noteTurnDelta(4000); // est 1000
if (turnOutputTokens() !== 1000) throw new Error(`estimate broken: ${turnOutputTokens()}`);
noteTurnProviderOutput(1200); // provider cumulative beats the estimate
if (turnOutputTokens() !== 1200) throw new Error(`provider mark broken: ${turnOutputTokens()}`);
noteTurnProviderOutput(1100); // stale/lower provider updates never regress
if (turnOutputTokens() !== 1200) throw new Error("provider high-water mark regressed");
noteTurnDelta(2000); // est 1500 now beats the stale provider mark
if (turnOutputTokens() !== 1500) throw new Error(`estimate must take over: ${turnOutputTokens()}`);
beginTurnMessage(); // next message resets per-message accumulation, keeps settled
noteTurnDelta(1600); // est 400
if (turnOutputTokens() !== 400) throw new Error(`beginTurnMessage must reset per-message state: ${turnOutputTokens()}`);
settleTurnMessage(1512); // message_end: provider-reported count lands
if (turnOutputTokens() !== 1512) throw new Error(`settle must land the accurate count: ${turnOutputTokens()}`);
settleTurnMessage(undefined); // aborted message: estimate joins the settled total
if (turnOutputTokens() !== 1512) throw new Error(`empty settle must add 0: ${turnOutputTokens()}`);
if (formatTokens(1512) !== "1.5k" || formatTokens(999) !== "999" || formatTokens(12_345) !== "12k") {
	throw new Error("formatTokens shape broken");
}

// surfaces: live header, streaming label, loader show ↑N while a turn runs
const tokLive = liveGroupHeaderLine(theme, 2, 1234, 0, 0, 0);
if (!tokLive.includes("↑1.5k")) throw new Error("live header missing token readout: " + JSON.stringify(tokLive));
const tokLabel = anim.streamingLabel("2s", true, "  (ctrl+t to expand)", 7);
if (!tokLabel.includes("↑1.5k") || !tokLabel.includes("2s")) throw new Error("streaming label missing token readout");
const tokLoader = anim.loaderLabel(3);
if (!tokLoader.includes("↑1.5k")) throw new Error("loader missing token readout: " + JSON.stringify(tokLoader));

// turn over → readout hidden everywhere
endTurnTokens();
const tokOff = liveGroupHeaderLine(theme, 2, 1234, 0, 0, 0);
if (tokOff.includes("↑")) throw new Error("inactive header must hide the token readout");
if (!anim.streamingLabel("2s", true, "  (ctrl+t to expand)", 7).includes("2s")) {
	throw new Error("streaming label must survive inactive tracker");
}
console.log("OK-TURN-TOKENS");

// ── Web tools (webToolSlots): details-driven summaries ──────────
// Mirrors the specs wired in custom-ui.ts's installWebToolSlots.
const spec = webToolSlots({
	label: "Search",
	argOf: (args) => (Array.isArray(args?.queries) ? `${args.queries.length} queries: ${args.queries[0]}` : (args?.query ?? "")),
	summary: (d) => (typeof d?.totalResults === "number" ? `${d.totalResults} sources` : undefined),
	live: (d) => (d?.phase === "search" ? `Searching "${d.currentQuery}"` : undefined),
});

// glance summary from details (not "N lines") — needs an open header and a
// closed child: two-tool running batch, first child
resetToolGroups();
trackGroupToolCall("w1"); trackGroupToolCall("w1b");
const wg = spec.renderResult(
	{ content: [{ type: "text", text: "answer" }], details: { queryCount: 2, successfulQueries: 2, totalResults: 12 } },
	{ expanded: false, isPartial: false }, theme, kctx("w1", { queries: ["a", "b"] }));
if (!plainRow(wg).includes("12 sources")) throw new Error("webToolSlots glance must use details summary");

// phase-only partial (empty text) falls back to the live phase line — the
// auto-opened newest child streams its phase
const wl = spec.renderResult(
	{ content: [{ type: "text", text: "" }], details: { phase: "search", currentQuery: "solo q" } },
	{ expanded: false, isPartial: true }, theme, kctx("w1b", { query: "solo q" }));
if (!plainRow(wl).includes('Searching "solo q"')) throw new Error("webToolSlots phase fallback broken: " + plainRow(wl));

// expanded leads with the details summary before the output body
toggleTool("w1");
const wx = spec.renderResult(
	{ content: [{ type: "text", text: "body line" }], details: { totalResults: 7 } },
	{ expanded: false, isPartial: false }, theme, kctx("w1", { query: "q" }));
if (!plainRow(wx).includes("7 sources") || !plainRow(wx).includes("body line")) throw new Error("webToolSlots expanded head/body wrong");
closeBatch();

// expanded call line shows the FULL argument (glance rows clip)
resetToolGroups();
trackGroupToolCall("w4"); trackGroupToolCall("w4b");
const longQuery = "x".repeat(200);
const plain = (c) => plainRow(c).replace(/\n+/g, "");
const wClipped = plain(spec.renderResult(
	{ content: [{ type: "text", text: "answer" }], details: {} },
	{ expanded: false, isPartial: false }, theme, kctx("w4", { args: { query: longQuery } })));
if (!wClipped.includes("…") || wClipped.includes(longQuery)) throw new Error("glance must clip long args");
toggleTool("w4");
const wFull = plain(spec.renderCall({ query: longQuery }, theme, kctx("w4", { args: { query: longQuery } }))).replace(/ ?│ {2}/g, "");  // unwrap the continuation prefixes
if (!wFull.includes(longQuery)) throw new Error("expanded call line must show the full arg: " + JSON.stringify(wFull));
closeBatch();
resetToolGroups();

// rail-safe wrapping: an over-wide running glance (`Search(<56-col arg>) ·
// Searching "<80-col query>"` clears 130 cols) must wrap under the tree
// column like every other row — a plain Text soft-wraps at column 0 and the
// continuation lands orphaned outside the rail. Non-auto-opened sibling of a
// running pair renders the live glance path (the newest child is the one
// auto-opened, its phase goes through resultLine).
resetToolGroups();
trackGroupToolCall("wp1"); trackGroupToolCall("wp2");
const wideQ = "long query number ".repeat(8);
const wWrapRaw = spec.renderResult(
	{ content: [{ type: "text", text: "" }], details: { phase: "search", currentQuery: wideQ } },
	{ expanded: false, isPartial: true }, theme, kctx("wp1", { args: { queries: [wideQ, "b"] } }));
const wWrapStrip = (s) =>
	s.replace(/\x1b\[[0-?]*[ -/]*[@-~]/g, "").replace(/\x1b\]8;;[^\x1b]*\x1b\\/g, "");
const wWrapLines = (Array.isArray(wWrapRaw) ? wWrapRaw : wWrapRaw.render(100)).map(wWrapStrip);
if (wWrapLines.length < 2) throw new Error("wide running glance must wrap: " + JSON.stringify(wWrapLines));
for (const l of wWrapLines) {
	// first line carries the label glyph, continuations the connector column
	if (!/^( ├─| ╰─| │  | {4})/.test(l)) throw new Error("glance continuation left the tree rail: " + JSON.stringify(l));
}
if (!wWrapLines.join("").includes('Searching "long query number')) {
	throw new Error("live phase text lost by the wrap: " + JSON.stringify(wWrapLines));
}
closeBatch();
resetToolGroups();

console.log("OK-WEB-TOOLS");

// ── subagent: tree slot over pi-subagents' own renderers ─────────
// pi-subagents ships renderCall/renderResult of its own, which draw full-width
// and rail-less. custom-ui.ts's resolver spreads a bespoke RENDERED_TOOLS slot
// over next(), so this slot (not the tool's own) is what the transcript draws.
resetToolGroups();
const subCall = (args, id = "sa1") => plainRow(subagent.renderCall(args, theme, kctx(id, { args })));
for (const [args, want] of [
	[{ agent: "scout" }, "Subagent(scout)"],
	[{ options: { tasks: [{ agent: "scout" }, { agent: "worker" }] } }, "scout · worker"],
	[{ options: { chain: [{ agent: "scout" }, { agent: "worker" }] } }, "scout → worker"],
	[{ workflow: "review" }, "workflow review"],
	[{ action: "steer", agent: "scout" }, "steer scout"],
]) {
	const got = subCall(args);
	if (!got.includes(want)) throw new Error(`subagent call arg: want ${JSON.stringify(want)}, got ${JSON.stringify(got)}`);
}
// `params.args` is the workflow script's INPUT object, not a nested params bag
// ("args requires workflow") — a workflow input named action/agent must not
// hijack the call row.
const hijack = subCall({ workflow: true, args: { action: "deploy", agent: "scout", tasks: [{ agent: "worker" }] } });
if (!hijack.includes("workflow (reply block)")) throw new Error("workflow input args must not drive the call row: " + hijack);
for (const leaked of ["deploy", "worker"]) {
	if (hijack.includes(leaked)) throw new Error(`workflow input ${JSON.stringify(leaked)} leaked into the call row: ` + hijack);
}

// five-peer fanout collapses to the first four + a remainder count
const many = subCall({ options: { tasks: ["a", "b", "c", "d", "e"].map((agent) => ({ agent })) } });
if (!many.includes("+1")) throw new Error("subagent call must summarize a wide fanout: " + many);

// a running row reads its activity from details.progress — the report text
// does not exist yet while the child is thinking/working
trackGroupToolCall("sa1");
trackGroupToolCall("sa1b");
const subLive = plainRow(subagent.renderResult(
	{ content: [{ type: "text", text: "" }], details: { mode: "single", progress: [{ currentTool: "bash", currentToolArgs: "rg TODO" }] } },
	{ expanded: false, isPartial: true }, theme, kctx("sa1", { args: { agent: "scout" } })));
if (!subLive.includes("Running… bash rg TODO")) throw new Error("subagent running glance must show the child's current tool: " + subLive);

// settled glance: status + turn/token stats from details, never "N lines"
const subSettled = plainRow(subagent.renderResult(
	{ content: [{ type: "text", text: "report body\n" }], details: { mode: "single", results: [{ agent: "scout", exitCode: 0, usage: { input: 60000, output: 7000, turns: 7 } }] } },
	{ expanded: false, isPartial: false }, theme, kctx("sa1", { args: { agent: "scout" }, isPartial: false })));
for (const want of ["complete", "⟳ 7", "67k tokens"]) {
	if (!subSettled.includes(want)) throw new Error(`subagent glance missing ${JSON.stringify(want)}: ` + subSettled);
}
if (/\blines\b/.test(subSettled)) throw new Error("subagent glance must not fall back to a line count: " + subSettled);

// a failed child is error-toned and counted; a parallel fanout leads with the
// agent count so `2 agents · 1 failed` reads at a glance
const subFailed = plainRow(subagent.renderResult(
	{ content: [{ type: "text", text: "child exited 1" }], details: { mode: "parallel", results: [
		{ agent: "scout", exitCode: 0, usage: { turns: 1, input: 10, output: 5 } },
		{ agent: "worker", exitCode: 1, usage: { turns: 3, input: 20, output: 5 } },
	] } },
	{ expanded: false, isPartial: false }, theme, kctx("sa1", { args: { agent: "scout" }, isPartial: false })));
for (const want of ["2 agents", "failed", "⟳ 4"]) {
	if (!subFailed.includes(want)) throw new Error(`subagent failed glance missing ${JSON.stringify(want)}: ` + subFailed);
}

// Upstream exit codes carry STATE, not just success: a foreground detach is
// `exitCode: -2, detached: true` (a NON-error result — the child keeps
// running), a stop is `exitCode: 1, stopped: true`. Neither may read "failed":
// the row's own status dot is already green, and the detach is user-requested.
const stateGlance = (details, extra = {}) => plainRow(subagent.renderResult(
	{ content: [{ type: "text", text: "" }], details }, { expanded: false, isPartial: false }, theme,
	kctx("sa1", { args: { agent: "scout" }, isPartial: false, ...extra })));
const detachRow = stateGlance({ mode: "single", results: [{ agent: "scout", exitCode: -2, detached: true, usage: { turns: 2, input: 100, output: 50 } }] });
if (!detachRow.includes("detached") || detachRow.includes("failed")) throw new Error("detached receipt must not read failed: " + detachRow);
const stopRow = stateGlance({ mode: "single", results: [{ agent: "scout", exitCode: 1, stopped: true }] });
if (!stopRow.includes("stopped") || stopRow.includes("failed")) throw new Error("stopped run must not read failed: " + stopRow);
const interruptRow = stateGlance({ mode: "single", results: [{ agent: "scout", exitCode: 1, interrupted: true }] });
if (!interruptRow.includes("stopped") || interruptRow.includes("failed")) throw new Error("interrupted run must not read failed: " + interruptRow);

// workflow children carry `success`/`state`, never an exit code: a caught child
// failure must still read failed, and an uncollected child must not read
// complete
const workflowFail = stateGlance({ mode: "workflow", results: [
	{ workflowKey: "a", agent: "scout", success: true },
	{ workflowKey: "b", agent: "worker", success: false, error: "tests broke" },
] });
if (!workflowFail.includes("failed") || !workflowFail.includes("2 agents")) throw new Error("workflow child failure not counted: " + workflowFail);
const workflowRunning = stateGlance({ mode: "workflow", results: [
	{ workflowKey: "a", agent: "scout", success: true },
	{ workflowKey: "b", agent: "worker", state: "running" },
] });
if (!workflowRunning.includes("running") || workflowRunning.includes("complete")) throw new Error("uncollected workflow child must not read complete: " + workflowRunning);

// an async launch receipt settles with NO results and an asyncId while the
// delegated run keeps going — `done` would be a lie (workflow launches are
// async by default)
const asyncRow = stateGlance({ mode: "workflow", results: [], asyncId: "0a1b2c3d-4567-8901-2345-678901234567", asyncDir: "/tmp/x" });
if (!asyncRow.includes("async 0a1b2c3d")) throw new Error("async launch receipt must name the run: " + asyncRow);

// an isError result shows its message, not just "failed" (pi-subagents throws
// on logical failure, so the error text is the whole content)
const subError = plainRow(subagent.renderResult(
	{ content: [{ type: "text", text: "unknown agent: nope" }], details: { mode: "management", results: [] } },
	{ expanded: false, isPartial: false }, theme, kctx("sa1", { args: { agent: "nope" }, isPartial: false, isError: true })));
if (!subError.includes("unknown agent: nope")) throw new Error("subagent error glance must show the message: " + subError);

// expanded: the stats line leads, the child's report follows
toggleTool("sa1");
const subExpanded = plainRow(subagent.renderResult(
	{ content: [{ type: "text", text: "## Verdict\nreport body\n\n" }], details: { mode: "single", results: [{ agent: "scout", exitCode: 0, usage: { turns: 7, input: 60000, output: 7000 } }] } },
	{ expanded: false, isPartial: false }, theme, kctx("sa1", { args: { agent: "scout" }, isPartial: false })));
for (const want of ["complete", "## Verdict", "report body"]) {
	if (!subExpanded.includes(want)) throw new Error(`subagent expanded body missing ${JSON.stringify(want)}: ` + subExpanded);
}
if (/\n\s*\n/.test(subExpanded.trim())) throw new Error("subagent expanded body must not trail blank rows: " + JSON.stringify(subExpanded));

// hidden child of a collapsed header renders nothing (still settles the dot)
toggleBatch(0);
const subHidden = plainRow(subagent.renderResult(
	{ content: [{ type: "text", text: "report body" }], details: { mode: "single", results: [{ agent: "scout", exitCode: 0 }] } },
	{ expanded: false, isPartial: false }, theme, kctx("sa1", { args: { agent: "scout" }, isPartial: false })));
if (subHidden.trim() !== "") throw new Error("subagent row under a closed header must render nothing: " + JSON.stringify(subHidden));
closeBatch();
resetToolGroups();

console.log("OK-SUBAGENT");

// ── Click plumbing: OSC 8 pi-action links ────────────────────────
// Links are inert until enableLinkActions patches a fullscreen TUI handle.
// before session_start: linkWrap is a no-op, actions still toggle state
if (linkWrap("x", "pi-action://node/tool/1") !== "x") throw new Error("linkWrap must be inert before enableLinkActions");

// settled batch: click the header → children visible; click again → hidden
trackGroupToolCall("k1"); trackGroupToolCall("k2"); closeBatch();
if (!handleActionUrl("pi-action://node/batch/0")) throw new Error("batch URL must dispatch");
if (!groupMode("k1").headerOpen || !groupMode("k2").headerOpen) throw new Error("header click must open depth 2");
if (groupMode("k1").outputOpen) throw new Error("header click must not open depth 3");
handleActionUrl("pi-action://node/batch/0");
if (groupMode("k1").headerOpen) throw new Error("header click must close depth 2 again");
// child toggle: glance row click opens depth 3, explicit close sticks
handleActionUrl("pi-action://node/tool/k1");
if (!groupMode("k1").outputOpen) throw new Error("tool URL must open the child's output");
handleActionUrl("pi-action://node/tool/k1");
if (groupMode("k1").outputOpen) throw new Error("tool URL must close the child's output");
// thought toggle
if (tree.branchScope(4242).contentOpen) throw new Error("thought must start closed");
handleActionUrl("pi-action://node/thought/4242");
if (!tree.branchScope(4242).contentOpen) throw new Error("thought URL must open the branch");
handleActionUrl("pi-action://node/thought/4242");
if (tree.branchScope(4242).contentOpen) throw new Error("thought URL must close the branch");
if (handleActionUrl("https://example.com")) throw new Error("non-action URLs must not dispatch");

// renderers reflect click state: glance row expands to call+output, with links
resetToolGroups();
trackGroupToolCall("c9"); trackGroupToolCall("c9b"); closeBatch();
handleActionUrl("pi-action://node/batch/0");
const collapsedRow = resultOf("c9");
if (!collapsedRow.includes("2 lines") || collapsedRow.includes("out2")) throw new Error("row must glance while collapsed");
handleActionUrl("pi-action://node/tool/c9");
const expandedRow = resultOf("c9");
if (!expandedRow.includes("out2")) throw new Error("click-expanded row must show full output");
handleActionUrl("pi-action://node/tool/c9");
resetToolGroups();

// headers carry OSC 8 targets only when links are enabled
const FAKE = "\x1b]8;;";
const bareHeader = groupHeaderLine(theme, 2, 900, false, "pi-action://node/batch/0");
if (bareHeader.includes(FAKE)) throw new Error("header must not emit links before enableLinkActions");
const realCaps = getCapabilities();
setCapabilities({ ...realCaps, hyperlinks: true });
const handle = {
	mode: "fullscreen",
	openUrl: (url) => { handle.opened = url; },
	requestRender() { handle.rendered = true; },
};
enableLinkActions(handle);
const linkedHeader = groupHeaderLine(theme, 2, 900, true, "pi-action://node/batch/0");
if (!linkedHeader.includes(FAKE)) throw new Error("header must emit OSC 8 links when enabled");
if (!linkedHeader.includes("pi-action://node/batch/0")) throw new Error("header missing batch link");
if (!linkedHeader.includes("▾")) throw new Error("open header must render the ▾ triangle");
const liveH = liveGroupHeaderLine(theme, 2, 1200, 0, 0, 0, "pi-action://node/batch/0");
if (!liveH.includes(FAKE)) throw new Error("live header must emit the batch link");

// fork-side linkWrap wraps labels with the thought URL
if (!tree.linkWrap("label", "pi-action://node/thought/9").includes(`${FAKE}pi-action://node/thought/9`)) {
	throw new Error("fork linkWrap must wrap the thought URL");
}

// URLs keep their own hyperlink: an action link must never cover (or nest
// inside) a URL span, while the surrounding text still toggles.
const URL = "https://example.com/a.(b)";
const urlWrapped = linkWrap(`see ${URL} now`, "pi-action://node/tool/u1");
if (!urlWrapped.includes(`${FAKE}${URL}\x1b\\`)) throw new Error(`URL must keep its own link: ${JSON.stringify(urlWrapped)}`);
if (!urlWrapped.includes(`${FAKE}pi-action://node/tool/u1`)) throw new Error("non-URL text must still carry the action link");
// the action span closes before the URL span opens (no nesting)
const seeClose = urlWrapped.indexOf(`see \x1b]8;;\x1b\\`);
const urlOpen = urlWrapped.indexOf(`${FAKE}${URL}`);
if (seeClose === -1 || urlOpen === -1 || seeClose > urlOpen) {
	throw new Error(`action link must close before the URL opens: ${JSON.stringify(urlWrapped)}`);
}
// a trailing sentence period stays outside the URL link
const dotted = linkWrap("go to https://example.com.", "pi-action://node/tool/u2");
if (!dotted.includes(`${FAKE}https://example.com\x1b\\`)) throw new Error("URL link must exclude the trailing period");
if (!dotted.includes(`https://example.com\x1b]8;;\x1b\\`)) throw new Error("URL link must close after the URL");

// dispatch through the patched openUrl toggles state; other URLs fall through
trackGroupToolCall("h1", undefined, "bash"); closeBatch();
if (!groupMode("h1").outputOpen) throw new Error("settled solo call must default open");
handle.openUrl("pi-action://node/tool/h1");
if (groupMode("h1").outputOpen !== false) throw Error("patched openUrl must toggle the child");
handle.openUrl("pi-action://node/tool/h1");
if (groupMode("h1").outputOpen !== true) throw Error("patched openUrl must toggle the child back");
handle.openUrl("https://example.com");
if (handle.opened !== "https://example.com") throw new Error("non-action URLs must reach the original handler");
disableLinkActions();
// regular mode: no action links, but URLs stay clickable via the terminal
const noAction = linkWrap("see https://example.com now", "pi-action://node/tool/u3");
if (!noAction.includes(`${FAKE}https://example.com\x1b\\`)) throw new Error("URLs must stay linked without action links");
if (noAction.includes("pi-action:")) throw new Error("regular mode must not emit action links");
setCapabilities(realCaps);
const bareAfter = groupHeaderLine(theme, 2, 900, false, "pi-action://node/batch/0");
if (bareAfter.includes(FAKE)) throw new Error("disableLinkActions must stop link emission");
resetToolGroups();
console.log("OK-CLICK-ACTIONS");

// ── Header style + diffstat section ─────────────────────────────
// grey bold header (never the old ANSI yellow), one-space indent
const styled = groupHeaderLine(theme, 2, 900, false, "pi-action://node/batch/0");
if (styled.includes("\x1b[33m")) throw new Error("header must not be yellow");
if (!styled.startsWith(" ") || !styled.includes("\x1b[1m")) throw new Error("header must be bold and indented one space");
// diffstat: its own OSC 8 span (never nested inside the header link), only
// once an Edit settled with changes
enableLinkActions({ mode: "fullscreen", openUrl: () => {}, requestRender() {} });
const statHeader = groupHeaderLine(theme, 2, 900, false, "pi-action://node/batch/0", { adds: 12, dels: 3 }, "pi-action://node/edits/0");
if (!statHeader.includes("+12") || !statHeader.includes("−3") || !statHeader.includes("pi-action://node/edits/0")) {
	throw new Error(`header diffstat missing: ${JSON.stringify(statHeader)}`);
}
if ((statHeader.match(/\x1b\]8;;/g) ?? []).length !== 4) throw new Error(`diffstat must be a separate link span: ${JSON.stringify(statHeader)}`);
if (!groupHeaderLine(theme, 2, 900, false, "pi-action://node/batch/0", { adds: 0, dels: 0 }, "pi-action://node/edits/0").includes("+0")) {
	// zero/zero still renders (edits with no net change are legit) — but a
	// batch with NO settled edits must not render the section at all
} else if (groupHeaderLine(theme, 2, 900, false, "pi-action://node/batch/0").includes("edits")) {
	throw new Error("header without diff must omit the diffstat section");
}

// edit registration feeds the header: sum over the batch's edits
resetToolGroups();
trackGroupToolCall("e1"); trackGroupToolCall("e2"); trackGroupToolCall("b1"); closeBatch();
const editKctx = (id, path) => kctx(id, { args: { path } });
edit.renderCall({ path: "a.ts" }, theme, editKctx("e1", "a.ts"));
edit.renderResult({ content: [{ type: "text", text: "ok" }], details: { diff: "+one\n+two\n-old\n" } }, { expanded: false, isPartial: false }, theme, editKctx("e1", "a.ts"));
edit.renderResult({ content: [{ type: "text", text: "ok" }], details: { diff: "+x\n-y\n-z\n" } }, { expanded: false, isPartial: false }, theme, editKctx("e2", "b.ts"));
const statRow = callOf("e1");
if (!statRow.includes("+3") || !statRow.includes("−3")) {
	throw new Error(`bare batch header must carry summed diffstat (+3 −3): ${JSON.stringify(statRow)}`);
}
// diffstat click = batch-wide edit override + opens the header itself
// (one click straight to the changes; bash rows untouched)
if (groupMode("e1").headerOpen) throw new Error("precondition: settled header must start closed");
handleActionUrl("pi-action://node/edits/0");
if (!groupMode("e1").headerOpen) throw new Error("diffstat click must open the header too");
if (!groupMode("e1").outputOpen || groupMode("e1").cap !== undefined) throw new Error("diffstat click must open all edits (uncapped)");
if (!groupMode("e2").outputOpen) throw new Error("diffstat click must open all edits");
if (groupMode("b1").outputOpen) throw new Error("edit override must not touch non-edit rows");
const openEdit = plainRow(edit.renderResult({ content: [{ type: "text", text: "ok" }], details: { diff: "+one\n+two\n-old\n" } }, { expanded: false, isPartial: false }, theme, editKctx("e1", "a.ts")));
if (!openEdit.includes("one") || !openEdit.includes("old")) throw new Error(`overridden edit row must render the diff: ${JSON.stringify(openEdit)}`);
handleActionUrl("pi-action://node/edits/0");
if (groupMode("e1").outputOpen || groupMode("e2").outputOpen) throw new Error("second diffstat click must close all edits");
if (groupMode("e1").headerOpen) throw new Error("second diffstat click must collapse the tree back (header too)");
// a header the user opened themselves survives diff-close
resetToolGroups();
trackGroupToolCall("mo1"); trackGroupToolCall("mo2"); closeBatch();
handleActionUrl("pi-action://node/batch/0"); // user opens the header
edit.renderCall({ path: "a.ts" }, theme, kctx("mo1", { args: { path: "a.ts" } }));
edit.renderResult({ content: [{ type: "text", text: "ok" }], details: { diff: "+a\n" } }, { expanded: false, isPartial: false }, theme, kctx("mo1", { args: { path: "a.ts" } }));
handleActionUrl("pi-action://node/edits/0");
if (!groupMode("mo1").outputOpen) throw new Error("diffstat click must open edits");
handleActionUrl("pi-action://node/edits/0");
if (groupMode("mo1").outputOpen || groupMode("mo2").outputOpen) throw new Error("second diffstat click must close edits");
if (!groupMode("mo1").headerOpen) throw new Error("a manually opened header must survive diff-close");
// per-row toggle dissolves the override — per-row defaults take over
handleActionUrl("pi-action://node/edits/0");
handleActionUrl("pi-action://node/tool/e1");
if (groupMode("e1").outputOpen) throw new Error("per-row close must stick");
if (groupMode("e2").outputOpen) throw new Error("override must dissolve after a per-row toggle");

// solo batch: the settled default keeps the header AND the single tool open
// (live cap); a header click collapses both, the next expands both again
resetToolGroups();
trackGroupToolCall("solo1", undefined, "read"); closeBatch();
if (!groupMode("solo1").headerOpen || !groupMode("solo1").outputOpen) throw new Error("settled solo batch must stay expanded");
if (groupMode("solo1").cap !== 16) throw new Error("settled solo output keeps the live cap");
handleActionUrl("pi-action://node/batch/0");
if (groupMode("solo1").headerOpen || groupMode("solo1").outputOpen) throw new Error("solo batch close must collapse both");
handleActionUrl("pi-action://node/batch/0");
if (!groupMode("solo1").headerOpen || !groupMode("solo1").outputOpen) throw new Error("solo batch click must expand the inner tool as well");

// EXCEPT edits: a settled solo edit batch keeps its header open but its diff
// does not auto-expand — only the diffstat click starts a diff expanded
resetToolGroups();
trackGroupToolCall("se1", undefined, "edit"); closeBatch();
edit.renderCall({ path: "a.ts" }, theme, kctx("se1", { args: { path: "a.ts" } }));
if (!groupMode("se1").headerOpen) throw new Error("settled solo edit header must stay open");
if (groupMode("se1").outputOpen) throw new Error("a settled edit diff must not auto-expand — only the diffstat does");
handleActionUrl("pi-action://node/batch/0"); // user collapse
if (groupMode("se1").headerOpen) throw new Error("solo edit header click must close the header");
handleActionUrl("pi-action://node/batch/0");
if (!groupMode("se1").headerOpen) throw new Error("solo edit header click must open the header");
if (groupMode("se1").outputOpen) throw new Error("header click must not expand an edit — only the diffstat does");
handleActionUrl("pi-action://node/edits/0");
if (!groupMode("se1").outputOpen) throw new Error("diffstat click must expand the solo edit");

// a solo batch with a reasoning block: the settled default keeps the header
// and the single call expanded while the thought branch stays collapsed
resetToolGroups();
trackGroupToolCall("sn1", undefined, "bash");
trackThoughtStart(600); // joins the open batch as a branch
closeBatch();
if (!groupMode("sn1").headerOpen) throw new Error("settled solo-with-thought header must stay open");
if (!groupMode("sn1").outputOpen) throw new Error("settled solo-with-thought call must stay expanded");
if (tree.branchScope(600).contentOpen) throw new Error("settled solo-with-thought must leave the thought collapsed");
handleActionUrl("pi-action://node/batch/0");
if (groupMode("sn1").headerOpen || groupMode("sn1").outputOpen) throw new Error("solo-with-thought header click must collapse the tree");
handleActionUrl("pi-action://node/batch/0");
if (!groupMode("sn1").outputOpen) throw new Error("solo-with-thought header click must expand the single tool");
if (tree.branchScope(600).contentOpen) throw new Error("solo-with-thought header click must leave the thought collapsed");

// expanded content is a click target too: every output line carries the
// node's toggle URL, so clicking the body collapses the node
resetToolGroups();
trackGroupToolCall("ct1", undefined, "bash"); closeBatch();
// (a settled solo batch is expanded by default — the output body is live)
const clickBody = bash.renderResult(
	{ content: [{ type: "text", text: "alpha\nbeta" }] },
	{ expanded: true, isPartial: false },
	theme,
	kctx("ct1", { args: { command: "x" } }),
);
const bodyLines = clickBody.render(100);
const clickable = bodyLines.filter((l) => l.includes("pi-action://node/tool/ct1"));
if (clickable.length !== 2) throw new Error(`expanded output lines must carry the toggle URL: ${JSON.stringify(bodyLines)}`);
disableLinkActions();
resetToolGroups();
console.log("OK-HEADER-DIFFSTAT");

console.log("OK-TREE");

// ── Resume repaint: rows that rendered before the grouping rescan ──
//
// Session-switch flows (launch resume, /resume, /fork) render the restored
// transcript BEFORE session_start rescans grouping — those rows render
// untracked (full-width call line, no tree grammar). The rescan must
// re-fire their row invalidators so they repaint through renderCall.
resetToolGroups();
const repaints = [];
const rowCtx = (id) => {
	const ctx = kctx(id);
	let rendered = "";
	const renderRow = () => {
		rendered = plainRow(bash.renderCall({ command: "echo hi" }, theme, ctx));
	};
	ctx.invalidate = () => setTimeout(renderRow, 0);
	renderRow();
	repaints.push(() => rendered);
};
rowCtx("rs1");
rowCtx("rs2");
if (!repaints.every((get) => get().includes("Bash(echo hi)"))) throw new Error("pre-scan sanity: row must render the call");
if (repaints.some((get) => /[├╰]─/.test(get()))) throw new Error("pre-scan rows must render untracked (no glyphs)");
scanToolGroupsFromHistory([
	{ type: "message", message: { role: "user", content: [{ type: "text", text: "go" }] } },
	{ type: "message", message: { role: "assistant", timestamp: 1, content: [{ type: "toolCall", id: "rs1" }, { type: "toolCall", id: "rs2" }] } },
]);
await waitFor(
	"rescan must repaint pre-scan rows with tree grammar",
	() => /[├╰]─/.test(repaints[0]()) && /[├╰]─/.test(repaints[1]()),
	() => JSON.stringify([repaints[0](), repaints[1]()]),
);
resetToolGroups();

// ── Streaming-args race: pi renders the call row before tool_call tracks it ──
resetToolGroups();
let raceRendered = "";
const raceCtx = kctx("ft1");
const renderRace = () => {
	raceRendered = plainRow(bash.renderCall({ command: "echo hi" }, theme, raceCtx));
};
raceCtx.invalidate = () => setTimeout(renderRace, 0);
renderRace(); // untracked first pass (args streaming)
if (/[├╰]─/.test(raceRendered)) throw new Error("pre-track sanity: row must render untracked");
trackGroupToolCall("ft1");
await waitFor(
	"tool_call must repaint the row it tracks",
	() => /[├╰]─/.test(raceRendered),
	() => JSON.stringify(raceRendered),
);
resetToolGroups();

// ── Streaming rows adopt into the tree at their FIRST render ─────
// pi renders the call row while args still stream, before tool_execution_start
// tracks it. Once the call's streaming has STARTED (toolcall_start delivered —
// noteStreamingCall), a live render context (isPartial, executionStarted:false)
// must adopt the row into the running batch at that very first render: a tree
// child from frame one, no full-width untracked line, and no reformat snap when
// execution starts. Adoption is opt-in: only render slots pass a context, so
// state queries (and the context-free kctx above) stay side-effect free.
resetToolGroups();
let streamRendered = "";
const streamArgs = { command: "ec" };
const streamCtx = { ...kctx("ad1", { args: streamArgs }), executionStarted: false };
noteStreamingCall("ad1"); // toolcall_start delivered
const renderStream = () => {
	streamRendered = plainRow(bash.renderCall(streamArgs, theme, streamCtx));
};
streamCtx.invalidate = () => setTimeout(renderStream, 0);
renderStream();
if (!/[├╰]─/.test(streamRendered)) throw new Error(`streaming row must render as a tree child on its first pass: ${JSON.stringify(streamRendered)}`);
if (groupMode("ad1").kind !== "child") throw new Error("streaming row must be tracked at first render");
trackGroupToolCall("ad1"); // execution start after args complete
trackGroupToolCall("ad1"); // tool_call fires too — no double-join
renderStream();
if (!/[├╰]─/.test(streamRendered)) throw new Error("execution start must keep the tree form (no untracked snap)");
resetToolGroups();

// Empty args but streaming STARTED (the provider streams empty arg deltas
// first): the row must still adopt — a bare `Bash` label born in tree form
// under the live header, with no snap when the args arrive.
resetToolGroups();
const bareArgsCtx = { ...kctx("ad2", { args: {} }), executionStarted: false };
noteStreamingCall("ad2");
const bareRendered = plainRow(bash.renderCall({}, theme, bareArgsCtx));
if (!/[├╰]─/.test(bareRendered)) throw new Error(`started streaming row with empty args must adopt (tree-form bare label): ${JSON.stringify(bareRendered)}`);
resetToolGroups();

// The PRE-START phase must NOT adopt: pi's shared content array creates the
// row as early as the first text delta — before toolcall_start — and adopting
// there would open a batch the narration's closeBatch immediately dissolves.
resetToolGroups();
const earlyCtx = { ...kctx("ad3", { args: {} }), executionStarted: false };
const earlyRendered = plainRow(bash.renderCall({}, theme, earlyCtx));
if (/[├╰]─/.test(earlyRendered)) throw new Error("pre-start streaming row must not adopt (stays untracked)");
if (groupMode("ad3").kind === "child") throw new Error("pre-start streaming row must not be tracked");
resetToolGroups();

// Narration must not dissolve a batch with a still-streaming member — an
// interleaved-block provider streaming text after a tool call would strand
// the adopted row hidden under a settled header otherwise.
resetToolGroups();
trackGroupToolCall("i1");
if (batchHasStreamingMembers()) throw new Error("no streaming member before noteStreamingCall");
noteStreamingCall("i1");
if (!batchHasStreamingMembers()) throw new Error("streaming member must block the narration close");
clearStreamingCalls();
if (batchHasStreamingMembers()) throw new Error("markers cleared at message_end must unblock the close");
closeBatch(); // and the close itself still works
resetToolGroups();

console.log("OK-RESUME-REPAINT");

// ── Tree wrapping: split-char preference, no stubby heads, link survival ──
setCapabilities({ ...realCaps, hyperlinks: true });
enableLinkActions({ mode: "fullscreen", openUrl: () => {}, requestRender() {} });
{
	const noAnsi = (s) => String(s).replace(/\x1b\[[0-?]*[ -/]*[@-~]/g, "").replace(/\x1b\]8;;[^\x1b]*\x1b\\/g, "");
	// the exact report: a store path in Bash(...) at the live width
	const path = "d=/nix/store/vkm2y7bxghg40xqly5h1rr9yy3v1qmmc-pi-coding-agent-0.84.2/lib/node_modules/pi-monorepo/dist";
	const cmd = `● Bash(${path}; sed -n '725,760p' $d)`;
	const wrapped = wrapTreeText(cmd, 109);
	const vis = wrapped.map((l) => noAnsi(l).replace(/ +$/, "").length);
	if (vis.some((n) => n > 109)) throw new Error(`tree wrap exceeds the width: ${JSON.stringify(vis)}`);
	if (vis[0] < 100) {
		throw new Error(`first line must fill the width (no stubby dot-only head): ${JSON.stringify(wrapped.map(noAnsi))}`);
	}
	// breaks happen after split characters whenever one exists in the span
	for (let i = 0; i + 1 < wrapped.length; i++) {
		const head = noAnsi(wrapped[i]).replace(/ +$/, "");
		if (!/[-_.,/]$/.test(head)) throw new Error(`line ${i} does not end at a split character: ${JSON.stringify(head.slice(-20))}`);
	}
	// a run with no split characters hard-breaks wherever it must
	const run = "x".repeat(250);
	const hard = wrapTreeText(run, 40);
	if (hard.some((l) => noAnsi(l).length > 40) || noAnsi(hard.join("")).length !== 250) {
		throw new Error("split-less runs must hard-break at the width");
	}
	// the OSC 8 link + SGR state survive every break
	const url = "pi-action://node/tool/xyz";
	const linked = wrapTreeText(linkWrap(`● Bash(${path}; ${"x".repeat(120)})`, url), 60);
	for (let i = 0; i + 1 < linked.length; i++) {
		if (!linked[i + 1].includes(`\x1b]8;;${url}\x1b\\`)) throw new Error(`continuation ${i + 1} lost the link`);
		if (!linked[i].includes("\x1b]8;;\x1b\\")) throw new Error(`line ${i} must close the link before the break`);
	}
	// SGR state re-applies on continuations
	const colored = wrapTreeText("\x1b[31mred ".repeat(40), 30);
	for (let i = 1; i < colored.length; i++) {
		if (!colored[i].startsWith("\x1b[31m")) throw new Error(`continuation ${i} lost its color`);
	}
	// The carried SGR must stay BOUNDED: theme.styled content repeats a
	// handful of color runs per line, and the old carry concatenated every
	// code (including each 39m close) forever — a 400-line highlighted write
	// ended up with a ~36 KB prefix on its last line and repainted at ~140 ms
	// per frame. Assert the bytes never grow with the line count.
	const runs = Array.from({ length: 400 }, () => "\x1b[38;2;1;2;3mkeyword\x1b[39m \x1b[38;2;4;5;6mstr\x1b[39m 1; // c").join("\n");
	const carried = wrapTreeText(runs, 80);
	const worst = carried.reduce((m, l) => Math.max(m, l.length), 0);
	if (worst > 1000) throw new Error(`SGR carry grows unbounded (max line ${worst} bytes)`);
	// 39m is a foreground RESET, not state to carry: once a run is followed by
	// `39m`, the next continuation must not re-open the previous color. (The
	// line that contains the `39m` itself still opens with the pre-reset color
	// and immediately cancels it — that's the correct ordering across a break.)
	const resetLines = wrapTreeText(`\x1b[31mred\x1b[39m\n${"plain ".repeat(20)}`, 20);
	const afterReset = resetLines.slice(2);
	if (afterReset.length === 0 || afterReset.some((l) => l.includes("\x1b[31m"))) {
		throw new Error(`39m must clear the carried foreground: ${JSON.stringify(resetLines)}`);
	}
	// a color set twice keeps ONE carried code, not two
	const doubled = wrapTreeText("\x1b[31m\x1b[32mgreen ".repeat(20), 20);
	for (const line of doubled.slice(1)) {
		if (line.startsWith("\x1b[31m")) throw new Error("a replaced color must not be carried alongside the new one");
		if (!line.startsWith("\x1b[32m")) throw new Error(`continuation must carry exactly the active color: ${JSON.stringify(line.slice(0, 40))}`);
	}
	// hard newlines force breaks and keep independent wrapping
	const multi = wrapTreeText("aaa\nbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", 20);
	if (noAnsi(multi[0]) !== "aaa") throw new Error(`hard newlines must force breaks: ${JSON.stringify(multi.map(noAnsi))}`);
	if (multi.slice(1).some((l) => noAnsi(l).length > 20)) throw new Error(`post-newline run must hard-break: ${JSON.stringify(multi.map(noAnsi))}`);
	// Blank lines are REAL content and must occupy a row. They used to be
	// swallowed (a hard break on an empty line pushed nothing), which made a
	// streaming write preview change height every time a source blank line
	// entered or left its tail window — the visible vertical ping-pong.
	const blanks = wrapTreeText("a\n\nb", 40).map(noAnsi);
	if (blanks.join("|") !== "a||b") throw new Error(`blank lines must be preserved: ${JSON.stringify(blanks)}`);
	// ... but a trailing newline is not a blank line, and a newline right after
	// a SOFT wrap maps to that same visual break (no extra row).
	const trailingBlank = wrapTreeText("a\n\n", 40).map(noAnsi);
	if (trailingBlank.join("|") !== "a|") throw new Error(`trailing newline must not stack blanks: ${JSON.stringify(trailingBlank)}`);
	const softThenHard = wrapTreeText(`${"ab ".repeat(10).trim()}\nz`, 10).map(noAnsi);
	if (softThenHard.some((line) => line === "")) throw new Error(`soft wrap + newline must not add a blank row: ${JSON.stringify(softThenHard)}`);
}
console.log("OK-TREE-WRAP");

// Consolidated thinking-fold: importing the modules exercises the whole
// fold → lib graph (a broken import here would be a silent renderer
// fallback in pi), and the pure helpers anchor the public surface.
if (typeof installThinkingFold !== "function") throw new Error("installThinkingFold missing");
if (formatThinkingSeconds(1500) !== "1.5s") throw new Error("formatThinkingSeconds broke");
if (formatStreamingThinkingSeconds(90_000) !== "1m 30s") throw new Error("formatStreamingThinkingSeconds broke");
// Pi 0.85 wraps every thinking section in a MouseRegion (per-block
// click-to-toggle). The fold must peel that wrapper off: it owns the row's
// interaction (its OSC 8 pi-action links win over MouseRegion on release) and
// tightenThinkingSpacing matches on RenderedThinkingSection. Left in place,
// the marked section is never found and reasoning silently falls back to
// FULL native rendering — the 0.85 "reasoning no longer folds" regression.
// The installed pi is the real 0.85+ component, so this exercises the exact
// upstream layout.
{
	const foldPatch = installThinkingFoldPatch({});
	try {
		const thinkMessage = {
			role: "assistant",
			timestamp: 4242,
			stopReason: "stop",
			content: [{ type: "thinking", thinking: "reasoning that must fold away" }],
		};
		foldPatch.beginMessage(thinkMessage, 0);
		foldPatch.completeMessage(thinkMessage, 2000);
		const component = new AssistantMessageComponent(thinkMessage, false);
		const kinds = component.contentContainer.children.map((child) => child.constructor.name);
		if (kinds.includes("MouseRegion")) {
			throw new Error(`pi's MouseRegion wrapper must be peeled off the fold section: ${JSON.stringify(kinds)}`);
		}
		if (!kinds.includes("RenderedThinkingSection")) {
			throw new Error(`folded reasoning must be a RenderedThinkingSection (fold fell back to native): ${JSON.stringify(kinds)}`);
		}
	} finally {
		foldPatch.dispose();
	}
}

// Compaction-era pi transcript lifecycle: a settled row is compacted
// (children dropped, rendered lines cached), REPLACED by compactedCopy() →
// freshCopy — a copy with NO fold state that INHERITS lastMessage, the fold's
// marker-bearing display clone — and thawed/rebuilt on the next interaction
// through TWO entries that both bypass the fold's updateContent state guard:
//   - thaw()/width change → buildContent(this.lastMessage)
//   - invalidate()/theme change/invalidateOnly → updateContent(this.lastMessage)
// If either entry adopts the clone as session source data, the next rebuild
// folds the fold into itself: the reasoning text IS the marker, so the row
// renders a correct "Thought for Xs" label over the raw
// ⟪thinking-fold:<ts>:<run>⟫ body. Both entries must resolve the clone
// through the fold's clone→source WeakMap. Assertions render EXPANDED rows
// (a click on the thought): collapsed sections hide the body, which blinds
// a marker check. The installed pi here may predate compaction (the hook is
// feature-detected), so install a stand-in `buildContent` BEFORE the patch —
// the shape pi has at extension-load time. Either way the marker must never
// reach the rendered lines.
const MARKER_PROBE = "thinking-fold:";
const UNSET_BUILDCONTENT = !("buildContent" in AssistantMessageComponent.prototype);
if (UNSET_BUILDCONTENT) {
	AssistantMessageComponent.prototype.buildContent = function (message) {
		this.contentContainer.clear();
		for (const block of message.content) {
			const text = block.type === "thinking" ? block.thinking : block.type === "text" ? block.text : "";
			if (text) this.contentContainer.addChild(new Text(text, 0, 0));
		}
	};
}
// pi's compaction stand-in: freshCopy semantics (a plain message is SPREAD, so
// lastMessage loses identity) plus a fresh container — compactedCopy replaces
// the settled row in the transcript.
const UNSET_COMPACTEDCOPY = !("compactedCopy" in AssistantMessageComponent.prototype);
if (UNSET_COMPACTEDCOPY) {
	const copyOf = (value) =>
		Array.isArray(value)
			? value.slice()
			: value !== null && typeof value === "object" && Object.getPrototypeOf(value) === Object.prototype
				? { ...value }
				: value;
	AssistantMessageComponent.prototype.compactedCopy = function () {
		const copy = Object.create(Object.getPrototypeOf(this));
		for (const [key, value] of Object.entries(this)) copy[key] = copyOf(value);
		copy.contentContainer = new this.contentContainer.constructor();
		copy.clear();
		copy.addChild(copy.contentContainer);
		return copy;
	};
}
// Leak assertions must look at an EXPANDED row: collapsed fold sections hide
// the body, so a marker in the content would be invisible to render().
const assertCleanExpanded = (component, what) => {
	const ts = component.lastMessage.timestamp;
	// The thought click is a TOGGLE with per-timestamp state — expand only if
	// not already open, or successive assertions would re-collapse the row.
	if (!branchScope(ts).contentOpen) handleActionUrl(`pi-action://node/thought/${ts}`);
	component.updateContent(component.lastMessage);
	const rendered = component.render(100).join("\n");
	if (rendered.includes(MARKER_PROBE)) {
		throw new Error(`${what} must never paint the fold marker: ${JSON.stringify(rendered)}`);
	}
	if (!rendered.includes("reasoning hidden behind the fold")) {
		throw new Error(`${what} must render the reasoning when expanded: ${JSON.stringify(rendered.slice(0, 400))}`);
	}
};
{
	const foldPatch = installThinkingFoldPatch({});
	try {
		resetToolGroups();
		initTheme("dark"); // Markdown rendering needs pi's theme singleton
		const thawMessage = {
			role: "assistant",
			timestamp: 6200,
			stopReason: "stop",
			content: [{ type: "thinking", thinking: "reasoning hidden behind the fold" }],
		};
		foldPatch.beginMessage(thawMessage, 0);
		foldPatch.completeMessage(thawMessage, 2000);
		const component = new AssistantMessageComponent(thawMessage, false);

		// Simulate pi's compact(): the row's children are dropped, its rendered
		// lines cached. Only buildContent can put them back.
		component.contentContainer.clear();

		// Simulate thaw(): pi rebuilds from lastMessage — the marked clone.
		if (!component.lastMessage) throw new Error("pi component must retain lastMessage for the thaw path");
		component.buildContent(component.lastMessage);
		if (!component.contentContainer.children.some((child) => child.constructor.name === "RenderedThinkingSection")) {
			throw new Error(
				`thaw must re-fold the reasoning: ${JSON.stringify(component.contentContainer.children.map((c) => c.constructor.name))}`,
			);
		}
		assertCleanExpanded(component, "thaw");

		// A row pi copied (compactedCopy → freshCopy) has NO fold state but
		// INHERITS lastMessage — the marked clone. Both of its rebuild entries
		// (buildContent from a thaw, and updateContent from invalidate — theme
		// change, invalidateOnly, tree walk) must resolve the clone to the real
		// message: adopting it as source data folds the fold into itself and
		// paints the raw marker as the thought body under a CORRECT label.
		// freshCopy → copyOf spreads a plain message into a NEW object: the copy
		// carries the same text with a different IDENTITY, so an identity-keyed
		// WeakMap cannot recognise it. This is the exact shape the live leak took
		// (the identity-preserving variant below had passed while the app leaked).
		const copy = new AssistantMessageComponent(undefined, false);
		copy.lastMessage = { ...component.lastMessage };
		copy.buildContent(copy.lastMessage);
		if (!copy.contentContainer.children.some((child) => child.constructor.name === "RenderedThinkingSection")) {
			throw new Error(
				`a copied row must fold its inherited clone: ${JSON.stringify(copy.contentContainer.children.map((c) => c.constructor.name))}`,
			);
		}
		assertCleanExpanded(copy, "copied row (buildContent entry)");

		// The invalidate() entry: the poison vector that produced the live leak
		// (theme change / invalidateOnly / tree walk → updateContent(lastMessage)
		// on a copy with no fold state).
		const copy2 = new AssistantMessageComponent(undefined, false);
		copy2.lastMessage = { ...component.lastMessage };
		copy2.updateContent(copy2.lastMessage);
		if (!copy2.contentContainer.children.some((child) => child.constructor.name === "RenderedThinkingSection")) {
			throw new Error(
				`invalidated copy must stay folded: ${JSON.stringify(copy2.contentContainer.children.map((c) => c.constructor.name))}`,
			);
		}
		assertCleanExpanded(copy2, "copied row (updateContent entry)");

		// And the original row is untouched by any of this.
		assertCleanExpanded(component, "original row");
	} finally {
		foldPatch.dispose();
	}
}
console.log("OK-THINK-FOLD-THAW");

// Compaction REPLACES a settled row: `children[i] = children[i].compactedCopy()`.
// The tree's thought-row invalidator is ONE callback per timestamp, registered
// by the row's last rebuild — so after the replacement it pointed at the
// detached original and a toggle repainted a component nobody renders. The
// symptom: expanding shows the branch label ("Thought for Xs") but no
// reasoning, and only an unrelated full repaint revives it — the "click a few
// times before the thinking appears" bug. The invalidator must follow the copy.
{
	const foldPatch = installThinkingFoldPatch({});
	try {
		resetToolGroups();
		initTheme("dark");
		const compactHistory = [
			{
				type: "message",
				message: {
					role: "assistant",
					timestamp: 7000,
					content: [
						{ type: "thinking", thinking: "reasoning revealed by one click" },
						{ type: "toolCall", id: "cc1", name: "bash", arguments: { command: "echo hi" } },
					],
				},
			},
		];
		trackGroupToolCall("cc1");
		closeBatch();
		scanToolGroupsFromHistory(compactHistory);

		const live = new AssistantMessageComponent(compactHistory[0].message, false);
		// pi replaces the settled row with the compaction copy; the original is
		// no longer in the transcript.
		const shown = live.compactedCopy();
		if (shown === live) throw new Error("compactedCopy stand-in must return a distinct row");
		if (shown.render(100).join("\n").includes("reasoning revealed by one click")) {
			throw new Error("collapsed settled row must not render its reasoning");
		}

		// One click on the thought row. The lib defers invalidators with
		// setTimeout(0) — drain them in the suite's single await instead of
		// calling updateContent by hand (which would mask the bug).
		if (!branchScope(7000).contentOpen) handleActionUrl("pi-action://node/thought/7000");
		await new Promise((resolve) => setTimeout(resolve, 5));
		if (!branchScope(7000).contentOpen) throw new Error("the click must open the thought row");
		const clicked = shown.render(100).join("\n");
		if (!clicked.includes("reasoning revealed by one click")) {
			throw new Error(
				`one expand click must repaint the REPLACEMENT row (invalidator still on the detached original): ${JSON.stringify(clicked.slice(0, 400))}`,
			);
		}
	} finally {
		foldPatch.dispose();
	}
}
if (UNSET_COMPACTEDCOPY) delete AssistantMessageComponent.prototype.compactedCopy;
if (UNSET_BUILDCONTENT) delete AssistantMessageComponent.prototype.buildContent;
console.log("OK-THINK-FOLD-COMPACT-COPY");

// Streaming click → full + follow mode: with the thought still streaming
// (no completedAt), the streamOpen flag renders ALL reasoning lines through
// the fold renderer (same interaction as clicking a tool call row) and
// persists across new content. The armed streamExpand mode also renders a
// FOLLOWING streaming thought in full without its own click; the next
// streaming click collapses that row and disarms the mode.
{
	const foldPatch = installThinkingFoldPatch({});
	try {
		resetToolGroups();
		initTheme("dark"); // Markdown rendering needs pi's theme singleton
		const lines = Array.from({ length: 8 }, (_, i) => `reasoning line ${i + 1}`);
		const streamMsg = {
			role: "assistant",
			timestamp: 5100,
			content: [{ type: "thinking", thinking: lines.join("\n") }],
		};
		foldPatch.beginMessage(streamMsg, 0); // streaming: no completeMessage
		const renderThink = (msg) => {
			const component = new AssistantMessageComponent(msg, false);
			const section = component.contentContainer.children.find(
				(child) => child.constructor.name === "RenderedThinkingSection",
			);
			if (!section) throw new Error(`streaming think must fold (no MouseRegion fallback): ${JSON.stringify(component.contentContainer.children.map((c) => c.constructor.name))}`);
			return section.render(100).join("\n");
		};
		// default streaming behavior: preview (last 5 lines) — early lines hidden
		if (renderThink(streamMsg).includes("reasoning line 1")) throw new Error("streaming preview must hide early lines");
		handleActionUrl("pi-action://node/thought/5100"); // streaming click → full
		const full = renderThink(streamMsg);
		if (!full.includes("reasoning line 1") || !full.includes("reasoning line 8")) {
			throw new Error(`streaming click must render the reasoning in full: ${JSON.stringify(full)}`);
		}
		handleActionUrl("pi-action://node/thought/5100"); // toggle back to preview
		if (renderThink(streamMsg).includes("reasoning line 1")) throw new Error("second streaming click must return to preview");
		handleActionUrl("pi-action://node/thought/5100"); // expand again…
		trackGroupToolCall("sq3"); // …then new content must NOT quash it
		if (!renderThink(streamMsg).includes("reasoning line 1")) throw new Error("stream expansion must persist across new content");
		// follow mode: a second streaming thought renders full without a click
		const streamMsg2 = {
			role: "assistant",
			timestamp: 5200,
			content: [{ type: "thinking", thinking: lines.join("\n") }],
		};
		foldPatch.beginMessage(streamMsg2, 0);
		if (!renderThink(streamMsg2).includes("reasoning line 1")) throw new Error("follow mode must render following thoughts full");
		handleActionUrl("pi-action://node/thought/5200"); // click collapses it and disarms the mode
		if (renderThink(streamMsg2).includes("reasoning line 1")) throw new Error("streaming click on a followed row must collapse it");
		const streamMsg3 = {
			role: "assistant",
			timestamp: 5300,
			content: [{ type: "thinking", thinking: lines.join("\n") }],
		};
		foldPatch.beginMessage(streamMsg3, 0);
		if (renderThink(streamMsg3).includes("reasoning line 1")) throw new Error("disarmed follow mode must return to streaming preview");
		resetToolGroups();
	} finally {
		foldPatch.dispose();
	}
}
// Model-behavior rules: the responses summary rule must key on the OpenAI
// model family, not the API alone. Proxies serve non-OpenAI models over
// openai-responses and stream FULL reasoning traces (observed: glm over
// commandcode, grok over xai/opencode) — classifying them as summary
// collapsed every standalone streaming thought to a bare label (the
// "reasoning no longer streams" regression), while in-batch branches stayed
// preview (they ignore the configured behavior), so only the batch-less case
// went dark.
{
	const behaviorOf = (identity) => resolveConfiguredThinkingBehavior(identity) ?? "trace";
	const cases = [
		// regression: glm over an openai-responses proxy must stream trace
		[{ api: "openai-responses", provider: "commandcode", model: "z-ai/glm-5.3-flashx" }, "trace"],
		[{ api: "openai-responses", provider: "xai", model: "grok-4.7" }, "trace"],
		// first-party OpenAI models over responses stay summary-only
		[{ api: "openai-responses", provider: "openai", model: "gpt-5.4" }, "summary"],
		[{ api: "openai-responses", provider: "github-copilot", model: "o3-mini" }, "summary"],
		// other APIs unchanged
		[{ api: "openai-completions", provider: "opencode-go", model: "glm-5.3-flash" }, "trace"],
		[{ api: "anthropic-messages", provider: "anthropic", model: "claude-x" }, "summary"],
	];
	for (const [identity, want] of cases) {
		const got = behaviorOf(identity);
		if (got !== want) throw new Error(`model-behavior ${JSON.stringify(identity)}: want ${want}, got ${got}`);
	}
}
console.log("OK-THINKING-FOLD");

// ── Live-theme fallback tier ─────────────────────────────
// With the base16 palette emptied (no stylix file), the resolvers fall
// through to the live pi theme (roles via getFgAnsi/getBgAnsi, which throw
// on absent colors), then to the static Ayu hexes.
const realBase16Cache = globalThis.__piCustomUiBase16CacheV2;
globalThis.__piCustomUiBase16CacheV2 = { palette: {}, raw: "", checkedAt: Date.now() };
const mkTheme = (mode) => ({
	getColorMode: () => mode,
	getFgAnsi: (c) => {
		if (c === "muted") return "\x1b[38;2;11;22;33m";
		if (c === "accent") return "\x1b[38;2;1;2;3m";
		if (c === "warning") return "\x1b[38;2;4;5;6m";
		if (c === "customMessageLabel") return "\x1b[38;2;21;22;23m";
		if (c === "thinkingLow") return "\x1b[38;2;31;32;33m";
		throw new Error(`unknown color ${c}`);
	},
	getBgAnsi: (c) => {
		if (c === "userMessageBg") return "\x1b[48;2;7;8;9m";
		throw new Error(`unknown bg ${c}`);
	},
});
setLiveThemeSource(() => mkTheme("truecolor"));
// base04 → muted role
if (base16Fg("base04", "000000") !== "\x1b[38;2;11;22;33m") throw new Error("fg must fall through to the theme tier");
// base01 → userMessageBg (the light-terminal band fix)
if (base16Bg("base01", "000000") !== "\x1b[48;2;7;8;9m") throw new Error("bg must fall through to the theme tier");
// absent optional role (syntaxComment) falls to the next role (muted)
if (base16Fg("base03", "000000") !== "\x1b[38;2;11;22;33m") throw new Error("absent role must fall to the next role");
// a throwing source degrades to the static Ayu hex tier
setLiveThemeSource(() => {
	throw new Error("no theme");
});
if (base16Fg("base04", "010203") !== "\x1b[38;2;1;2;3m") throw new Error("unresolvable tiers must use the static fallback");
// palette tier wins again once the stylix cache is back
setLiveThemeSource(() => mkTheme("truecolor"));
globalThis.__piCustomUiBase16CacheV2 = realBase16Cache;
if (base16Fg("base04", "000000") === "\x1b[38;2;11;22;33m") throw new Error("palette tier must win over the theme tier");
// shimmer: truecolor theme colors recolor the gradient vs the static rainbow;
// 256color mode must NOT parse theme SGR (no honest RGB) — stays static.
// (The palette must be emptied again here — the assertion above restored it,
// and the palette tier outranks the theme tier. The stops differ from every
// other smoke section on purpose: the shimmer cache keys on epoch+theme,
// not on palette CONTENT within the 500ms TTL, so reused stops could hit a
// stale entry computed under the earlier real-palette state.)
const THEME_TIER_STOPS = ["base0D", "base0E"];
setLiveThemeSource(() => mkTheme("truecolor"));
globalThis.__piCustomUiBase16CacheV2 = { palette: {}, raw: "", checkedAt: Date.now() };
const themedShimmer = shimmerFrame("Thinking…", 3, THEME_TIER_STOPS);
setLiveThemeSource(undefined);
const staticShimmer = shimmerFrame("Thinking…", 3, THEME_TIER_STOPS);
if (themedShimmer === staticShimmer) throw new Error("theme tier must recolor the shimmer");
if (!/\x1b\[38;2;\d+;\d+;\d+m/.test(staticShimmer)) throw new Error("static shimmer tier lost");
setLiveThemeSource(() => mkTheme("256color"));
const mode256Shimmer = shimmerFrame("Thinking…", 3, THEME_TIER_STOPS);
if (mode256Shimmer !== staticShimmer) throw new Error("256color mode must keep the static shimmer");
setLiveThemeSource(undefined);
console.log("OK-THEME-TIER");
disableLinkActions();
setCapabilities(realCaps);

// ── Validation-failed tool calls still join the batch ───────────
// pi fires tool_call from beforeToolCall, which runs AFTER
// validateToolArguments — a call whose args fail schema validation never
// emits it. custom-ui therefore tracks on tool_execution_start (forwarded
// before validation); trackGroupToolCall must be idempotent since valid
// calls fire both events. Regression: the failed edit row must re-render as
// a tree child (glyph + rail), not dangle full-width untracked.
resetToolGroups();
const vctx = kctx("vfail", { args: { path: "a.ts" } });
const preTrack = plainRow(edit.renderCall({ path: "a.ts" }, theme, vctx));
if (preTrack.includes("├") || preTrack.includes("╰")) throw new Error("pre-track render must be untracked");
trackGroupToolCall("vfail");
trackGroupToolCall("vfail"); // tool_call may fire too — no double-join
if (groupMode("vfail").kind !== "child") throw new Error("tracked row must be a batch child");
const vCall = plainRow(edit.renderCall({ path: "a.ts" }, theme, vctx));
if (!vCall.includes("tool call")) throw new Error("solo failed edit must host its live batch header");
if (!vCall.includes("╰─") && !vCall.includes("├─")) throw new Error("failed edit row must carry a tree glyph");
// a settled batch keeps hiding failed children like any other (no special case)
trackGroupToolCall("t9"); trackGroupToolCall("vfail2"); closeBatch();
if (plainRow(edit.renderCall({ path: "b.ts" }, theme, kctx("vfail2", { args: { path: "b.ts" } }))).length !== 0) {
	throw new Error("hidden child of a settled batch must render nothing");
}
resetToolGroups();
console.log("OK-VALIDATION-FAIL-RAIL");

// ── write: syntax highlighting + tail preview while streaming ───
// The streaming preview used to pin the file's head (and render it flat);
// what an in-progress write is doing lives at the tail, and the content is
// highlighted through pi's highlighter (which reads the real theme
// singleton — the mock theme above only tags roles, it never sees the SGR).
initTheme("dark");
resetToolGroups();
trackGroupToolCall("w1");
const writeLines = Array.from({ length: 30 }, (_, i) => `const v${i} = ${i}; // line ${i}`);
const writeArgs = { path: "/tmp/demo.ts", content: `${writeLines.join("\n")}\n` };
const writeCtx = kctx("w1", { args: writeArgs });
const streamRaw = write.renderCall(writeArgs, theme, writeCtx).render(120).join("\n");
const streamRow = plainRow(write.renderCall(writeArgs, theme, writeCtx));
if (streamRow.includes("const v0 ")) throw new Error(`streaming write preview must not show the head: ${JSON.stringify(streamRow)}`);
if (!streamRow.includes("const v29 = 29")) throw new Error(`streaming write preview must show the tail: ${JSON.stringify(streamRow)}`);
if (!/… \(\d+ earlier lines\)/.test(streamRow)) throw new Error(`trimmed head must be marked: ${JSON.stringify(streamRow)}`);
if (!/\x1b\[38;2;\d+;\d+;\d+mconst/.test(streamRaw)) throw new Error("streaming write preview must syntax-highlight .ts content");

// A newer call taking the batch's auto-open cap must NOT shrink the earlier
// write's preview: the call-row preview height is fixed (10 rows plus the
// trim marker), not driven by the tree's result cap. The old code followed
// outputCap(mode), so each additional write in the same message flipped the
// previous block 16→10 rows — the vertical jumping.
const streamHeight = write.renderCall(writeArgs, theme, writeCtx).render(120).length;
trackGroupToolCall("w1-newer");
const demotedRaw = write.renderCall(writeArgs, theme, writeCtx).render(120).join("\n");
if (demotedRaw.split("\n").length !== streamHeight) {
	throw new Error(`demoted write preview changed height: ${streamHeight} → ${demotedRaw.split("\n").length}`);
}
if (!plainRow(demotedRaw).includes("const v29 = 29")) throw new Error("demoted write preview must keep the tail");

// unknown extension → pi's plain toolOutput fallback (no highlighter)
resetToolGroups();
trackGroupToolCall("w2");
const txtArgs = { path: "/tmp/notes.txt", content: "plain text" };
const txtRaw = write.renderCall(txtArgs, theme, kctx("w2", { args: txtArgs })).render(120).join("\n");
if (!txtRaw.includes("[toolOutput]")) throw new Error("unknown extensions must fall back to plain toolOutput coloring");

// settled + deliberately expanded (ctrl+o lifts the solo batch's live cap):
// full file from the head, still highlighted
resetToolGroups();
trackGroupToolCall("w3");
closeBatch();
walkTree(true);
const settledRaw = write
	.renderResult({ content: [{ type: "text", text: "Successfully wrote to /tmp/demo.ts" }] }, { expanded: false, isPartial: false }, theme, kctx("w3", { args: writeArgs }))
	.render(120)
	.join("\n");
const settledRow = stripSgr(settledRaw);
if (!settledRow.includes("const v0 = 0") || !settledRow.includes("const v29 = 29")) {
	throw new Error(`settled write output must show the whole file: ${JSON.stringify(settledRow)}`);
}
if (!/\x1b\[38;2;\d+;\d+;\d+mconst/.test(settledRaw)) throw new Error("settled write output must syntax-highlight");

// Args stream in MODEL order — content-first streams are real (observed in a
// session: `{"content":…, "path":…}`). The path is unknown for most of the
// stream, so the preview must still color from the shebang sniff, and the
// sniffed/remembered language must never override the real path once it
// arrives.
const streamBody = Array.from({ length: 40 }, (_, i) => (i % 5 === 4 ? "" : `const value${i} = ${i}; // line ${i}`));
streamBody.unshift("#!/usr/bin/env node");
const streamText = streamBody.join("\n");
resetToolGroups();
trackGroupToolCall("w4");
const contentFirstArgs = { content: streamText }; // no path yet
const contentFirstRaw = write.renderCall(contentFirstArgs, theme, kctx("w4", { args: contentFirstArgs })).render(120).join("\n");
if (!/\x1b\[38;2;\d+;\d+;\d+mconst/.test(contentFirstRaw)) {
	throw new Error("content-first stream with a shebang must highlight before the path arrives");
}
// no path and nothing recognizable → pi's plain fallback, not a wrong guess
resetToolGroups();
trackGroupToolCall("w5");
const proseArgs = { content: "plain prose, no shebang\nsecond line" };
const proseRaw = write.renderCall(proseArgs, theme, kctx("w5", { args: proseArgs })).render(120).join("\n");
if (!proseRaw.includes("[toolOutput]")) throw new Error("pathless non-code content must fall back to plain toolOutput");
// exact language is remembered on the row's renderer state, so later
// pathless re-renders keep coloring
resetToolGroups();
trackGroupToolCall("w6");
const rememberCtx = kctx("w6", { args: { path: "/tmp/demo.ts", content: streamText } });
write.renderCall({ path: "/tmp/demo.ts", content: streamText }, theme, rememberCtx);
const rememberedRaw = write.renderCall({ content: streamText }, theme, rememberCtx).render(120).join("\n");
if (!/\x1b\[38;2;\d+;\d+;\d+mconst/.test(rememberedRaw)) throw new Error("remembered exact language must survive later pathless renders");

// Height stability: as the tail window slides, the preview grows to the cap
// and then keeps a CONSTANT row count — blank source lines no longer make it
// breathe (wrapTreeText used to swallow them).
resetToolGroups();
trackGroupToolCall("w7");
const heights = new Set();
let lastHeight = 0;
for (let n = 10; n <= streamText.length; n += 23) {
	const args = { content: streamText.slice(0, n) };
	const height = write.renderCall(args, theme, kctx("w7", { args })).render(120).length;
	if (height < lastHeight) throw new Error(`streaming preview height must not shrink: ${lastHeight} → ${height} at n=${n}`);
	lastHeight = height;
	if (n > 700) heights.add(height);
}
if (heights.size !== 1) throw new Error(`preview height must be fixed once the window is full: ${[...heights]}`);
resetToolGroups();
console.log("OK-WRITE-PREVIEW");

// ── read: expanded file contents are syntax-highlighted ─────────
// (pi's native read renderer highlights through the same table; the tree row
// used to color every line plain toolOutput.)
const readCtx = { args: { path: "/tmp/demo.ts" }, isError: false };
const readRaw = readTextResult(
	{ content: [{ type: "text", text: "const answer = 42;\nfunction f() { return answer; }" }] },
	{ expanded: true, isPartial: false, language: readLanguage(readCtx) },
	theme,
)
	.render(100)
	.join("\n");
if (!/\x1b\[38;2;\d+;\d+;\d+mconst/.test(readRaw)) throw new Error("expanded read output must syntax-highlight");
if (!stripSgr(readRaw).includes("function f() { return answer; }")) throw new Error("expanded read output must show every line");
// An error result is a message, not file contents: no language, plain coloring.
const readErrorRaw = readTextResult(
	{ content: [{ type: "text", text: "ENOENT: no such file or directory" }] },
	{ expanded: true, isPartial: false, language: readLanguage({ ...readCtx, isError: true }) },
	theme,
)
	.render(100)
	.join("\n");
if (/\x1b\[38;2;/.test(readErrorRaw)) throw new Error("read errors must not be syntax-highlighted");
// The cap note is appended after highlighting and stays muted. Check the note
// itself, not the line's carried SGR prefix: pi 1.6's highlighter colors plain
// code text, so a continuation line re-opens the previous line's foreground
// (`set → 39`), which the tree wrapper emits before the note's own color.
const readCappedRaw = readTextResult(
	{ content: [{ type: "text", text: "const a = 1;\nconst b = 2;\nconst c = 3;" }] },
	{ expanded: true, isPartial: false, language: "typescript" },
	theme,
	2,
)
	.render(100)
	.join("\n");
const readCappedNote = readCappedRaw.split("\n").find((line) => line.includes("more lines"));
const readCappedNoteText = readCappedNote?.slice(readCappedNote.indexOf("[muted]"));
if (!readCappedNote || readCappedNoteText === undefined || readCappedNoteText.includes("38;2;")) {
	throw new Error(`read cap note must stay muted: ${JSON.stringify(readCappedNote)}`);
}
console.log("OK-READ-HIGHLIGHT");


// ── codemode: the script is visible while it streams ─────────────// The tree row used to show only the FIRST line of the script until the model
// finished writing it (pi's native renderer showed a capped preview of the
// code itself), and the script then disappeared from the running result as
// soon as the first nested call streamed in. Both are regressions against the
// native renderer.
const cmCode = Array.from({ length: 14 }, (_, i) => `const v${i} = await tools.read({ path: "f${i}.ts" });`).join("\n");
resetToolGroups();
trackGroupToolCall("cm1");
const cmStreamCtx = kctx("cm1", { args: { code: cmCode }, executionStarted: false });
const cmStreamRaw = codemode.renderCall({ code: cmCode }, theme, cmStreamCtx).render(120).join("\n");
const cmStreamRow = stripSgr(cmStreamRaw);
if (!cmStreamRow.includes('const v0 = await tools.read({ path: "f0.ts" })')) {
	throw new Error(`streaming codemode row must show the script: ${JSON.stringify(cmStreamRow)}`);
}
if (cmStreamRow.includes("const v10") || !cmStreamRow.includes("more lines")) {
	throw new Error("streaming script preview must be head-capped with a marker");
}
if (cmStreamRow.includes('codemode(const v0')) throw new Error("script must not be duplicated into the call line");
if (!/\x1b\[38;2;\d+;\d+;\d+mconst/.test(cmStreamRaw)) throw new Error("streaming codemode script must syntax-highlight");
// ctrl+o lifts the preview cap
const cmExpandedRows = codemode
	.renderCall({ code: cmCode }, theme, { ...cmStreamCtx, expanded: true })
	.render(120)
	.join("\n");
if (!stripSgr(cmExpandedRows).includes("const v13")) throw new Error("expanded streaming preview must show the whole script");
// Execution start is NOT a phase boundary for the script: pi keeps rendering
// the call slot, but the result slot does not exist until codemode sends its
// first nested-call update — and a script with NO nested calls sends none until
// it finishes. Gating the preview on `executionStarted` left the script
// invisible for that whole window (the actual "I only see one line" bug).
resetToolGroups();
trackGroupToolCall("cm2");
const cmExecCall = stripSgr(
	codemode
		.renderCall({ code: cmCode }, theme, kctx("cm2", { args: { code: cmCode }, executionStarted: true }))
		.render(120)
		.join("\n"),
);
if (!cmExecCall.includes("const v0")) throw new Error("executing call row must keep the script preview");
// ...and the running RESULT carries only the nested-call statuses, so the
// script is not duplicated while the row is open.
const cmCalls = [{ name: "read", args: '{"path":"f0.ts"}', status: "running" }];
const cmRunRow = stripSgr(
	codemode
		.renderResult({ content: [], details: { calls: cmCalls } }, { expanded: false, isPartial: true }, theme, { ...cmStreamCtx, executionStarted: true })
		.render(120)
		.join("\n"),
);
if (cmRunRow.includes("const v0")) throw new Error("running result must not duplicate the script");
if (!cmRunRow.includes("read")) throw new Error("running result must list the nested calls");
// settled + deliberately expanded (ctrl+o lifts the live cap): the whole
// script, still above the call status
resetToolGroups();
trackGroupToolCall("cm3");
closeBatch();
walkTree(true);
const cmSettledRow = stripSgr(
	codemode
		.renderResult(
			{ content: [{ type: "text", text: "Script completed\nWall time 0.4 seconds\nOutput:\n" }, { type: "text", text: "fine" }], details: { calls: [{ name: "read", args: "{}", status: "ok", durationMs: 12 }] } },
			{ expanded: false, isPartial: false },
			theme,
			kctx("cm3", { args: { code: cmCode } }),
		)
		.render(120)
		.join("\n"),
);
if (!cmSettledRow.includes("const v13")) throw new Error(`settled expanded codemode shows the whole script: ${JSON.stringify(cmSettledRow)}`);
if (cmSettledRow.includes("Script completed")) throw new Error("the codemode result header must be dropped");
resetToolGroups();
console.log("OK-CODEMODE-SCRIPT");

// ── codemode end-to-end through pi's real ToolExecutionComponent ─
// The slot assertions above cannot see pi's row ASSEMBLY: the CALL slot is
// always rendered, the RESULT slot only once a result exists. Driving the real
// component pins the phase where the script must stay visible — execution has
// started but no result exists yet (codemode sends no update until its first
// nested call, and a script without nested calls never sends one until it
// finishes). Rendering the script only in renderResult left exactly that
// window blank.
initTheme("dark");
resetToolGroups();
noteStreamingCall("cm-e2e");
trackGroupToolCall("cm-e2e");
const e2eRow = new ToolExecutionComponent(
	"codemode",
	"cm-e2e",
	{},
	{ showImages: false, outputPad: 0 },
	{ renderShell: "self", renderCall: codemode.renderCall, renderResult: codemode.renderResult },
	{ requestRender() {} },
	process.cwd(),
);
const e2eCode = "const a = await tools.bash({ command: 'x' });\nreturn 'ok';";
const e2eText = () => stripSgr(e2eRow.render(100).join("\n"));
e2eRow.updateArgs({ code: e2eCode });
if (!e2eText().includes("const a = await")) throw new Error("e2e: script must show while args stream");
e2eRow.markExecutionStarted();
if (!e2eText().includes("const a = await")) {
	throw new Error(`e2e: script must stay visible after execution starts with no result yet: ${JSON.stringify(e2eText())}`);
}
e2eRow.updateResult({ content: [], details: { calls: [{ name: "bash", args: "x", status: "running" }] } }, true);
if (!e2eText().includes("const a = await")) throw new Error("e2e: script must stay visible while a nested call runs");
if (!e2eText().includes("bash")) throw new Error("e2e: nested call status must show while running");
e2eRow.updateResult(
	{
		content: [
			{ type: "text", text: "Script completed\nWall time 0.1 seconds\nOutput:\n" },
			{ type: "text", text: "ok" },
		],
		details: { calls: [{ name: "bash", args: "x", status: "ok", durationMs: 5 }] },
	},
	false,
);
const e2eSettled = e2eText();
if (!e2eSettled.includes("const a = await") || !e2eSettled.includes("ok") || e2eSettled.includes("Script completed")) {
	throw new Error(`e2e: settled row must show script and clean output: ${JSON.stringify(e2eSettled)}`);
}
resetToolGroups();
console.log("OK-CODEMODE-E2E");




