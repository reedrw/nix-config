---
name: pi-ui
description: Architecture and hard-won constraints of the custom-ui pi extension suite (home-modules/extra/pi/plugins/) — read before editing anything in plugins/
---

Load this skill before editing any file under `home-modules/extra/pi/plugins/`.
The extensions implement a custom tool UI (batched tool calls, folded reasoning,
inline images, compact user messages). Most of the constraints below were learned
the hard way; violating them fails silently.

## Ownership & module layout

- **Rendering never registers tools**: since pi 1.0.1, `custom-ui.ts` attaches
  ALL its renderers (built-ins read/edit/write/grep/find/ls/bash, the web
  tools, nix-comma's `nix_provision`) through ONE `pi.registerToolRenderer()`
  resolver consulting the module-level `RENDERED_TOOLS` map. The resolver
  resolves at render time — restored sessions and later-registered tools
  included — and spreads `next()` under its slots, so the underlying tool
  (pi's or another extension's) keeps executing untouched. Renderer-only
  overrides cannot conflict with `registerTool` ownership.
- **Tool-name ownership is exclusive**: only one extension may `registerTool` a
  given name (pi errors on conflicts). `bash` is registered by `nix-comma.ts`
  (pi's built-in definition + its PATH spawn hook, so provisioning works even
  with custom-ui disabled); custom-ui only draws it. No other tool is
  re-registered anywhere — including `read`, whose inline kitty-placeholder
  image rendering (merged from the former image-history.ts) rides entirely on
  the resolver.
- Rendering slots are shared via `plugins/lib/custom-ui.ts` (a `lib/` plugin kind —
  not auto-loaded by pi, but installed to `~/.pi/agent/extensions/lib/` for
  `./lib/…` relative imports).
- **thinking-fold lives inside the suite** (`lib/thinking-fold/`, the former
  vendored `pi-thinking-fold` package; the former `thinking-fold-redraw.ts`
  shim is the deferred-repaint listener inside `installThinkingFold`). It is
  installed by `custom-ui.ts` unconditionally BEFORE the `customUiEnabled()`
  gate — with the style off it still folds reasoning in pi's native look.
  Because it shares the entry's module graph, the old globalThis channels are
  gone: the fold imports the lib's tree helpers (`branchScope`,
  `forkBatchHeaderLine`, glyphs, `registerThoughtRow`) and `animState()`
  directly, and publishes timings via the lib's `noteThinkingTiming` /
  `thoughtTiming` registry (`__piCustomUiThoughtTimings` — still globalThis:
  the lib is instantiated per extension entry, and /reload keeps globalThis).
  Multi-file `lib/<dir>/` trees are packaged recursively by
  `plugins/default.nix` (all regular files, relative paths preserved — JSON
  data and LICENSE included). ALL lib files ship in ONE derivation: node/jiti
  resolve imports to each file's REAL store path (symlinks dereferenced), so
  per-file derivations strand lib-internal relative imports (`../custom-ui.ts`)
  in a sibling store path that doesn't exist. Symptom was "Cannot find module
  './shared-settings/index.ts'" at extension load.
- **Theme coupling is a three-tier resolver**: all raw-SGR color goes through
  `base16Fg`/`base16Bg` (lib): (1) the nix-generated stylix palette at
  `~/.pi/agent/extensions/lib/base16.json` wins when present — exact scheme;
  (2) the live pi `Theme` — roles mapped per base16 name in `THEME_FG_ROLES`/
  `THEME_BG_ROLES` (getFgAnsi/getBgAnsi THROW on absent colors — try the next
  role); returns the theme's own SGR, correct for the terminal's color mode;
  (3) static Ayu Dark hexes. custom-ui.ts's `session_start` (first ctx-bearing
  event) publishes `setLiveThemeSource(() => ctx.ui.theme)` — `ctx.ui.theme` is
  a live getter over pi's theme singleton, so `/theme` changes are tracked
  with no event hook; the source lives on globalThis (shared by every lib
  instance). The shimmer gradient parses theme RGB ONLY in truecolor mode
  (`themeNameRgb`); 256color keeps static fallbacks (no honest RGB). Cache
  keys: shimmer palettes key on palette epoch + theme instance id (WeakMap)
  + color mode + stops; the smoke's theme-tier section must use stops unique
  to that section (cache keys don't distinguish palette CONTENT within the
  500ms TTL, so reused stops can hit entries computed under an earlier
  palette state). Without the palette file the bands follow the theme's
  polarity (light theme → light band) instead of rendering dark Ayu bands
  under light-theme text.
- **Renderers resolve at render time; register the RESOLVER at load time**:
  `pi.registerToolRenderer` (pi ≥ 1.0.1) made the old register-every-tool-at-
  load rule obsolete — the resolver is consulted per render by tool name
  (interactive-mode's `getRegisteredToolDefinition` → `resolveToolRenderers`,
  used by the restored-transcript, live `tool_call`, and streaming-update
  paths alike), so the session-switch pitfall (restored transcript rendering
  before extensions rebind — the old "skill loads break tool grouping on
  resume" bug) cannot occur for renderers. The resolver itself must still be
  registered during extension load, never in `session_start`. Functionality
  that needs `registerTool` (nix-comma's bash spawn hook, `nix_provision`)
  keeps the load-time rule.
- **Shared state must live on `globalThis`**: each extension may get its own module
  instance of the lib, so cross-extension state (e.g. tool batch tracking) uses a
  `globalThis` singleton (`__piCustomUi*` keys), not module scope.
- `genericSlots(label, argOf)` in the lib gives any tool the full treatment in ~3
  lines. ALL renderer-less tools are auto-covered by default (the resolver
  falls back to `genericSlots(genericLabel(toolName), genericArgOf)` when
  `next()` yields no `renderCall` — MCP tools, bare registerTool extensions),
  so every call rides the tree/batch machinery. `RENDERED_TOOLS` holds bespoke
  slots by name (web tools, nix_provision, pi-subagents' `subagent`);
  `UNSTYLED_TOOLS` opts a name out of the auto-cover; a tool shipping its own
  `renderCall` is left untouched by the AUTO-COVER (the former
  `__piCustomUi.maybeDecorate` globalThis API and the ToolExecutionComponent
  prototype patch are gone — the resolver made both unnecessary). A bespoke
  slot is the exception: it is spread over `next()`, so it REPLACES a tool's own
  renderers — that is how `subagent` (pi-subagents ships call/result renderers
  of its own) joins the tree. Everything else pi-subagents draws is
  `setWidget`/own-keybinding UI (async widget, FleetView, /subagents panes) and
  stays outside the resolver's reach. `pi.getAllTools()` exposes no `execute`, so a resolver still
  cannot re-render a tool it has no slot for, but it needs no cooperation from
  the tool's own extension either.

## Compiled into pi-bolt: data paths and build cost

Every extension here is AOT-compiled into the `pi-bolt` binary at build time
(`pkgs/pi-bolt/compile.nix`) — that is ~188 ms of every startup. Two things
follow, both of which fail quietly otherwise:

- **Never resolve a data file through `import.meta.url`.** Bun constant-folds it
  to the path on the build machine, so `readFileSync(new URL("./x.json",
  import.meta.url))` works when the extension runs from files and throws ENOENT
  once it is compiled in. Use `lib/agent-dir.ts` — `agentPath("extensions", …)`
  — and keep the `import.meta.url` path only as an `existsSync` fallback (see
  `lib/thinking-fold/model-behaviors.ts`). The compiled copy is only
  used while the deployed file is unchanged; anything you hand-edit straight
  into `~/.pi/agent` keeps loading from its files.
- **Editing any file here rebuilds the compiled pi-bolt** (bundle + AOT + a
  ~300 MB copy: about a minute), and the build fails if extension loading
  measures ≥ 20 ms. That number means a fingerprint did not match and an
  extension fell back to TypeScript, so read the build log's `extension load:`
  line rather than assuming the build is fast.

## Rendering pitfalls

- **Never call `context.invalidate()` synchronously from a render slot**: it
  re-enters the row's `updateDisplay()` mid-rebuild and duplicates every
  component. Defer with `setTimeout(0)` (see `settleStatus`).
- **Renderer exceptions are silent**: pi catches slot exceptions and swaps in its
  fallback renderer (raw truncated output). A TDZ/ReferenceError in a renderer
  looks like "glances disappeared". Debug by running a real session JSONL through
  `scanToolGroupsFromHistory` + renderers with a mock theme and count throws.
- **pi 1.6: `render()` returns `readonly string[]`**, and `Container` returns
  its cached array until children change. Copy before keeping or mutating what
  a component returned (`[...comp.render(width)]`); the two sites that must
  are `RenderedThinkingSection.prepare` (keeps Markdown's array as
  `fullLines`) and `SectionedSettingsList.render` (passes a submenu's array
  through). 1.6 also colors plain code text with the theme foreground (1.5
  left it unstyled), so a tree continuation line re-opens a `set fg → 39`
  prefix before its own color — assert on the text segment, not the whole
  line, when checking that something is "not highlighted".
- **Hook `buildContent` AND resolve clones, not just `updateContent`** (thinking-fold): the pi
  bundled in Pi-Bolt 1.3.1 (a fork of upstream v1.6.0) compacts the settled transcript — `compact()` drops
  a row's children and caches its rendered lines, and `scheduleTranscriptCompaction`
  REPLACES every settled row with `compactedCopy()` → `freshCopy`, a copy with
  NO fold state that INHERITS `lastMessage` — the fold's marker-bearing display
  clone. Two rebuild entries then bypass `updateContent`'s state guard:
  thaw()/width change → `buildContent(this.lastMessage)`, and
  invalidate()/theme change/invalidateOnly → `updateContent(this.lastMessage)`.
  If either adopts the clone as source data, the next rebuild folds the fold
  into itself — the reasoning text IS the marker — and the row renders a
  correct "Thought for Xs" label over the raw `⟪thinking-fold:<ts>:<run>⟫`
  body (the "why is my reasoning a placeholder" bug; only visible when the
  row is expanded — collapsed sections hide the body, which blinds naive
  marker checks). The patch now hooks `buildContent` too, feature-detected:
  this machinery is **Pi-Bolt-only**. npm's published dist has no
  `buildContent`, `compactedCopy`, `compact` or `scheduleTranscriptCompaction`
  at all (checked for 1.5.2 and 1.6.0), so no `.d.ts` declares them and the
  hooks are dead code on an upstream pi. Verify them against the real Pi-Bolt
  binary, not the npm tree (see the version-skew note under Typecheck). Every
  entry resolves incoming messages through a WeakMap of clone → source
  message, with the same resolution as defense in depth at the top of
  `rebuild`. THREE traps, each of which produced a false "fixed":
  1. the native `updateContent` calls `this.buildContent` internally, so
     re-entry must be suppressed (`inNativeBuild`) or the hook recurses
     forever;
  2. **the clone's identity does not survive pi's copy** — `freshCopy` copies
     fields with `copyOf`, which spreads any plain object, so a compaction
     copy's `lastMessage` is a NEW object with the same marker text. An
     identity-keyed WeakMap (clone → source message) MISSES it, the marker is
     adopted as source data, and the row renders its correct label over a
     marker body. The clone therefore carries the source message on an own
     ENUMERABLE SYMBOL property (`Symbol.for(...)`): spreads copy symbol keys
     (non-enumerables are skipped), and symbols are invisible to
     `JSON.stringify`/`Object.keys`, so they cannot reach a session file or a
     rendered line. `sourceOf()` reads the stamp first, then the WeakMap;
  3. leak assertions must render EXPANDED rows — collapsed sections hide the
     body — and a harness that copies rows must mirror `compactedCopy()`
     exactly (`clear()` + `addChild(new Container)`); without that it renders
     the ORIGINAL row's children and reports a clean pass while the app leaks.
  A fourth trap is about REPAINTING rather than markers: the tree keeps ONE
  thought-row invalidator per timestamp (`registerThoughtRow` → a Map) set by
  the row's last rebuild, but compaction REPLACES the row with
  `compactedCopy()`. The invalidator then points at the detached original, so
  a header/thought/ctrl+o toggle repaints a component nobody renders — the
  reasoning stays hidden (or stale children stay printed under a closed
  header) until some unrelated full repaint thaws the copy. `compactedCopy` is
  patched (feature-detected) so the copy takes over the timestamp's
  invalidator. Test it by clicking once and draining deferred invalidators —
  NEVER by calling `updateContent` by hand in the assertion, which masks the
  bug. Covered by `OK-THINK-FOLD-THAW` and `OK-THINK-FOLD-COMPACT-COPY`; the
  live symptoms were also replayed from a real session JSONL (grouping scan →
  open batches → rows → compaction copies → invalidations → expand).
- **`ctx.ui.notify` is not hookable** (no renderer/event); prefer folding notices
  into tool-result content (a `tool_result` handler may return replacement
  `content`) — see `nix-comma.ts`.
- **Consumed input suppresses repaint**: the TUI input loop `return`s on
  `{ consume: true }` from `onTerminalInput` listeners BEFORE the
  `requestImmediateRender()` that follows every keypress, and the UI context
  exposes no requestRender. The fold consumes ctrl+t and mutates components,
  so folds would apply only on the next key. Fix (inside `installThinkingFold`'s
  session_start): a non-consuming listener registered BEFORE the toggle
  listener fires first, matches the same keybinding, and defers a render one
  tick via the shared anim handle (`animState().requestRender`, captured from
  a zero-line `setWidget` factory in custom-ui's session_start; widgets,
  unlike footers, can be additive).

## Transcript tree & the one Thinking indicator

- **Tree model**: the transcript is an interactive tree. Every tool batch is
  a disclosure header (`▸/▾ Thought for Xs · Ran N tool calls` — bold grey
  base03, italic, one leading space; collapsed by
  default when settled — except a SOLO batch of a reading tool, which stays
  open); glance rows
  and thinking branches are its children
  (`├─`/`╰─`, visible iff the header is open, one column in so the glyphs sit under the header's `▾` — every child prefix, continuation, and output rail shares that column);
  each child's output/reasoning is depth 3 (visible iff the child is open).
  `│` appears ONLY as the through-connector on the content lines of an
  expanded mid-list child (`│  ` = 3 cells for thinking, `│` + the 5-cell
  result indent for tool output); the last child (`╰─`) has no connector.
  **wrapTreeText** (lib, used by PrefixedText instead of pi-tui's
  wrapTextWithAnsi): splits tokens after `- _ / . ,` and spaces, hard-breaks
  split-less runs at the width, fills lines to the brim (no stranded stubby
  heads), re-opens the active OSC 8 link + SGR state on every continuation
  and closes them at each line end. Hard `\n` = forced break. Do NOT patch
  pi-tui's wrapper for this — the lib owns the tree wrapping. The carried
  SGR is a NORMALIZED per-group state (`SgrState`: fg / bg / attribute map),
  not a concatenation: 39/49 and the attribute close codes replace or clear
  their group, and codes queued on a hard `\n` are folded in too. Never go
  back to accumulating code strings — the old version appended every code
  (each theme `\x1b[39m` included) forever, so continuation prefixes grew
  O(n²) in color runs: a 400-line syntax-highlighted write re-opened a
  ~36 KB prefix on its last line and the expanded row cost ~140 ms per
  repaint (linkWrap rescans every byte).
  Blank lines in the content are REAL rows: a hard `\n` on an empty line
  pushes a blank line, EXCEPT right after a soft wrap (that newline maps to
  the break the wrapper already made). The old `if (lineW > 0)` guard
  silently swallowed every blank line — it made a streaming preview change
  height whenever a source blank line slid through its tail window
  (the "vertical ping-pong").
  The streaming write preview in `renderCall` uses a FIXED line cap
  (`STREAM_PREVIEW_LINES`, or `MAX_EXPANDED_CONTENT_LINES` when pi's
  `context.expanded` is set by ctrl+o) — do NOT drive it from
  `outputCap(mode)`: the auto-open cap moves to whichever call is newest, so
  several writes in one message made earlier previews shrink 16→10 rows
  mid-stream (visible vertical jumping).
  The codemode slot keeps the script in `renderCall` for the WHOLE partial
  life of the row: while the args stream AND while the script executes. pi
  always renders the call slot, but the result slot only exists once codemode
  sends its first nested-call update — and a script with no nested calls sends
  none until it finishes — so gating the preview on `context.executionStarted`
  (or drawing the script only in `renderResult`) leaves the script invisible
  for most of the run. The partial `renderResult` therefore carries ONLY the
  nested-call status lines (no script duplicate), the call-row preview is
  head-capped at `STREAM_PREVIEW_LINES` (whole script with ctrl+o), and the
  settled expanded view shows the full script above the call statuses and
  output. Only `mode.outputOpen` rows grow: earlier children of a running batch
  keep the one-line glance.
  The codemode result header (`Script completed\nWall time …\nOutput:\n`) is
  a SEPARATE content block: drop the block like pi's native renderer does.
  The old end-anchored regex applied to the JOINED text never matched, so
  every expanded row printed the header as output.
  `new Text("   ", 0, 0)` renders NOTHING (pi-tui's Text drops
  whitespace-only content), so a rail-carrying blank separator needs
  `TreeBlankLine` — the old codemode separator rows were silently absent.
  Write-preview LANGUAGE resolution (`writeLanguage`) must not depend on
  `args.path` alone: tool args stream in MODEL order and providers do emit
  `content` before `path` (observed in a real session — the path arrived only
  at the end of a 250-line write, so the preview sat unhighlighted the whole
  time). Order of resolution: exact `getLanguageFromPath(path)`, remembered
  exact language on `context.state` (`WriteRowState.writeLang`, survives
  later pathless renders), then a first-line shebang/`<?php`/`<!doctype`
  sniff. Never cache a sniff as exact — only path-derived languages are
  remembered, so the sniff yields when the real path appears.
  The read row's expanded content is highlighted through the same table:
  `readLanguage(context)` (path extension; an error result gets NO language —
  its text is a message, not code) feeds `highlightReadLines`, which
  custom-ui.ts's with-images fallback also uses. The cap note is appended
  AFTER highlighting so the highlighter never tints it, and only the capped
  slice is highlighted (the lead-in window keeps block-comment state).
  Expanded CONTENT is clickable too: thinking text (fold renderer) and tool output
  (`ClickToggle` around every `expandedBlock`/`liveStream`/edit diff) carry
  the node's own toggle URL per line, so clicking the body collapses it.
  `ClickToggle` MUST cache its linked lines per width (and drop the cache in
  `invalidate()`): pi's frame layout calls `render()` on every component each
  frame, and `ToolExecutionComponent.render` renders a self-shell row's
  container a SECOND time for its blank-line patch. Uncached, the toggle
  re-linkified a whole expanded block on every repaint (and twice per frame).
  A batch whose LAST child is a thinking branch ends with one blank line
  (fold `trailingBlank`, set when `scope.last`) — tool children get their
  separation from the next block's own spacing, branch rows must supply
  it themselves. Standalone thoughts pad both sides as before.
- **OSC 8 does NOT stack**: an inner `]8;;` opener silently closes the
  outer span, and nothing after the inner closer is linked. NEVER nest or
  whole-line-wrap when a segment already carries a link (e.g. the anchor
  row: wrap ONLY the `├─ Thought…` label with the thought URL — the header
  line inside it keeps its own batch URL). Turn-summary thinking time is
  clamped per message to its wall span and capped at the turn duration —
  leaked live entries (aborted streams) must not inflate it.
- **`linkWrap` is URL-aware**: it splits every wrapped string into runs —
  bare URLs (`https?://`, `www.`; trailing sentence punctuation/unmatched
  closers trimmed, `www.` target gets `https://`) and pre-existing OSC 8
  spans stay opaque and keep a plain hyperlink that just opens the target;
  only the remaining text gets the pi-action toggle URL. pi's Markdown emits
  no OSC 8, so URLs in reasoning/tool output are plain text and are linkified
  here; this also means URLs stay clickable in regular (non-fullscreen) mode
  (URL links are emitted whenever `getCapabilities().hyperlinks`, the action
  link still requires `linksEnabled()`). Adding another raw `]8;;` wrapper
  around rendered text re-introduces the nesting bug — route it through
  `linkWrap`.
- **pi's dist is NOT patched anymore**: the former `pkgs/alias.nix` postFixup
  seds are covered by other means now — fullscreen wheel scroll is pi's
  native `fullscreenWheelScrollLines` setting (0.99+), and the lib's `installTightSelfRows`
  strips the blank pi pushes above every self-shell row plus shifts
  `handleMouse` events back (post-0.84 upstream assumes the blank line for
  click y-coordinates — feature-detected). Module identity with pi's own
  imports is guaranteed: the extension loader's jiti alias table resolves
  `@earendil-works/pi-tui` / `@earendil-works/pi-coding-agent` to pi's own
  module instances (loader.js `getAliases()`), so prototype patches from
  extensions reach the real classes. Don't re-add dist seds.
- **Pi 0.85 wraps each thinking section in a `MouseRegion`** (per-block
  click-to-toggle in fullscreen — `AssistantMessageComponent` also gained
  `thinkingVisibilityOverrides`; 0.84.x rendered the Markdown bare). The fold
  finds marked sections by matching `Markdown.text`, so it MUST peel the
  wrapper (`unwrapThinkingSection` in `renderer.ts`) and replace the wrapper
  itself: `getMarkdownInternals` fails on a `MouseRegion` (its `child` is
  TS-private — reach it through a structural view, never by intersecting the
  type), which silently sends `replaceMarkedThinkingSections` down its
  "pi changed its layout" fallback to FULL native rendering. Symptom was
  "reasoning no longer folds after the 0.85 update". `tightenThinkingSpacing`
  also matches on `RenderedThinkingSection`, so leaving the wrapper around the
  replacement would strand blank spacers. Dropping pi's wrapper is safe:
  `tui-alt-screen` activates a clicked OSC 8 `pressedUrl` via `openUrl`
  BEFORE dispatching the MouseRegion click, so the fold's `pi-action://`
  links keep owning the row. The fold also clears
  `thinkingVisibilityOverrides` before rendering the marked copy (only on its
  own path — the ctrl+t native path keeps pi's click-to-hide), since a stale
  override makes pi emit its hidden `Text` instead of the marker-bearing
  Markdown and defeats detection.
- **Streaming rows adopt at first render; untracked repaint is restore-only**: pi
  renders a tool's call row while args stream (before the `tool_call` event) and
  renders a restored transcript before `session_start`'s rescan. LIVE streaming
  rows join the tree immediately: `groupMode(id, context)` — only render slots
  pass a context — calls `trackGroupToolCall` when the id is untracked and the
  context proves the live streaming render (`isPartial === true &&
  `executionStarted === false`) AND the call's streaming has started
  (`s.streamingCalls.has(id)` — recorded by the entry's `message_update`
  handler on `toolcall_start`/`toolcall_delta` via `noteStreamingCall`, cleared
  at `message_end` and `agent_start`). Two traps make the gate load-bearing:
  (1) pi's message content array is SHARED across streaming events, so the TUI
  creates the row as early as the first text delta — before `toolcall_start`,
  args empty — and adopting there opens a batch the narration's `closeBatch`
  dissolves on the next text delta, stranding the row as a hidden child of a
  settled batch (renders `▸ Ran N tool calls` forever). The event boundary is
  what makes adoption chronologically safe: every earlier text delta's
  closeBatch already ran. (2) Interleaved-block providers (text AFTER a tool
  call in one message) would strand the streaming member when narration closes
  the batch — the entry's text_delta close is guarded with
  `batchHasStreamingMembers()`. Adopted rows never render untracked (the old
  full-width "long word wraps at column 0" snap) — the pre-start phase renders
  untracked until `toolcall_start`, and `trackGroupToolCall`'s idempotency
  makes the later execution_start a no-op. Restored rows (results present →
  `isPartial` false) still render UNTRACKED in the pre-scan pass;
  `scanToolGroupsFromHistory` snapshots the pre-scan invalidator registry and
  re-fires it for ids the scan tracks (resetToolGroups would otherwise wipe
  the registry and leave those rows untracked forever).
  Children (tool ids + thinking timestamps) merge into one chronological
  `children` list per batch — renderers walk it to place `├─`/`╰─`.
- **Header diffstat**: once Edit calls in a batch settle, the header gains
  a summed `+N −M` section (green/red) — a SEPARATE OSC 8 span after the
  header link (never nested — an inner opener closes the outer). Clicking
  it (`pi-action://node/edits/<i>`) sets `batch.editsOpen`, a batch-wide
  override of edit-row output flags (dissolved by per-row toggles or
  ctrl+o walks), and OPENING also opens the batch header — one click
  straight to the changes. EDIT rows keep their diffs open by default,
  running or settled, solo or not — and any SETTLED batch holding an edit
  keeps its HEADER open too (batchOpen checks `editIds`; the diff is what
  the user came to read) — so on a batch whose header is already open the
  FIRST diffstat click closes the diffs and the second reopens them.
  A SOLO batch (exactly ONE tool call,
  reasoning branches or not) also toggles that call's output when the
  header is clicked — one click expands the block while any thought
  branches stay collapsed (a single tool call leaves no ambiguity about
  which node the click meant); multiple tools grow node by node. The
  diffstat is a FULL toggle: opening from it also collapses the header it
  opened again (a user-opened header survives). Auto-
  open of the newest child's output (16-line cap) applies to EVERY running
  batch, reasoning block or not (independent of the header-CLICK rule above).
  The old solo-with-reasoning exemption from auto-open
  made the first call of a thinking turn — usually think → one tool — the
  only calls that never showed output while running; do not reintroduce it.
- **Nested calls are not batch members**: pi fires `tool_execution_start` (and
  `tool_call`/`tool_result`/`tool_execution_end`) for a codemode script's
  `tools.x()` and any `ctx.executeTool()` call, with `parentToolCallId` set and
  id `<parent>/<n>`. They never get a transcript row — the parent's result
  renders them. `trackGroupToolCall(id, parentToolCallId)` drops them, and the
  entry forwards the id verbatim. Tracking them (the pre-fix behavior) made the
  batch header announce `Ran 4 tool calls` for one call, demoted the visible
  row out of the newest-child slot (so no auto-open — the codemode row sat as a
  one-line glance while running, with `├─` instead of `╰─`) and left invisible
  ids as the batch's last child. Symptom was "the codemode script is one line
  again", but it affects every nested-call tool.
- **State machine**: batch open/closed is USER state with live defaults
  (`open?` + `stickyClosed?` on each batch; `openTools`/`closedTools`/
  `openThoughts` sets on the state). A RUNNING batch auto-opens and its
  newest child auto-opens with a 16-line cap; a user collapse of a running
  batch is sticky (wins over auto-open until re-open); settled batches
  default closed EXCEPT a SOLO batch (exactly one tool call) of a READING
  tool — `SOLO_EXPANDED_TOOLS` in the lib, i.e. bash/write/read/edit/ls/find/
  grep, the calls whose expanded body is what the user came to read: its
  header and
  that call's output stay open (same 16-line cap, so a long output does not
  jump at settle — it keeps exactly the partial view it showed while
  running, cap note included) while its thought branches stay collapsed —
  one call is not worth a
  collapse. A solo call of ANYTHING else (web tools, subagent, codemode,
  MCP, …) settles closed like any other batch: one glance line is its whole
  story. The tool name per call id comes from `tool_execution_start`
  (`trackGroupToolCall(id, parentId, toolName)`) and from the history scan's
  `toolCall` parts; an UNKNOWN name takes the closed path — never guess, or
  a restored row could expand a tool that was supposed to stay a glance.
  EDIT rows are open by default on top of these rules (via `editIds`),
  and a settled batch holding ANY edit keeps its header open too (see
  batchOpen) — non-edit rows in it stay glances. A user-opened child
  persists. There are NO derived
  `collapsed`/`folded`/`latest` flags and no `effectiveExpanded` precedence
  chain — clicks flip exactly one node's flag (`pi-action://node/batch/<i>`,
  `node/tool/<id>`, `node/thought/<ts>` OSC 8 links,
  fullscreen only), and
  ctrl+o walks every node via `walkTree`, and that walk is a **gesture, not a
  state** (`armToolExpandGesture` registers a non-consuming `onTerminalInput`
  listener per session_start). Preferred path: read pi's documented
  `ctx.ui.getToolsExpanded()` once at listener time and once on the next tick
  (`observeToolExpand`) — the listener runs before pi's editor action, and only
  a DIFFERENCE is a gesture, so a row click or a mid-stream flag sync cannot
  move the tree. Fallback only for a pi without that getter (`expandReader`
  returns undefined): observe the per-row `setExpanded` pass, armed for one tick.
  Two constraints made the old unguarded observer impossible: pi 0.85's
  per-row result `MouseRegion` calls `setExpanded`, and an unguarded observer
  turned ANY such click into a whole-tree walk — one click on a row cell
  without a click region expanded every batch and thought (that walk's
  invalidations is the "UI lags" part of the bug). The getter is a declared
  ExtensionUIContext member (since 0.51.2), so the path is typechecked; the
  prototype observer is the fallback, not the norm. `installTightSelfRows`
  also strips that MouseRegion for self-shell rows (`createResultRegion`
  returns the component unwrapped) so an uncovered cell falls through to
  text selection instead of flipping pi's per-row `expanded` behind the
  tree's back; foreign tools keep pi's native click-to-expand.
  `scanToolGroupsFromHistory` mirrors the live
  rules on restore.
- **Leading thoughts anchor the batch (§2.3)**: a contiguous run of
  pure-thinking messages directly before a batch's first tool call joins it
  — the FIRST becomes the anchor and HOSTS the header line in the fold
  renderer (via the lib's `forkBatchHeaderLine` + linkWrap, direct imports); the
  rest are ordinary branches. Visible text or a user message dissolves the pending
  run (hosting would reorder the think past the narration). No absorption:
  thinking always renders at its true chronological position whenever its
  ancestors are open — a branch of a closed header renders zero lines
  (fold's stripped-message path). The fold registers a per-timestamp
  invalidator (`registerThoughtRow`) on first render so tree state changes
  (anchor assignment, open/close, `╰─`→`├─` reglyphing, tick-driven header
  animation) re-render thought rows — the old "fold rows have no
  invalidator" gap is closed, and `__piCustomUiRerenderThought` nudges are
  gone with it.
- **One Thinking indicator (unification rule)**: the running batch header is
  the ONLY animated element while a batch runs (`batchHeaderAnimated()` = a
  batch is running — every running batch has a visible live header, even
  solo and sticky-closed; the dead-air loader reads it). A thought streaming
  mid-batch renders a branch row with a STATIC `Thinking… 3s` label +
  preview; fresh thinking (no batch) keeps the animated standalone label
  ({ frame, batchOpen, spinnerFrame, inProgressDot, streamingLabel, tick } —
  shared clock; base16 SGR, no Theme needed). pi's loader is hidden on
  thinking_delta (`setWorkingVisible(false)`), restored on
  tool_call/text_delta/user message/agent_end — NOT on thinking_end
  (flicker between consecutive thinking blocks). The fold's streaming label
  must render through a pi-tui **Text**, not Markdown (raw SGR gets
  mangled); its timer runs at 80ms. The in-progress tool dot is dotsCircle
  (2-cell frames, spaces are anti-wiggle padding — do not trim).

## Compact user messages & `!` shell commands

Both share the compact look via prototype patches in custom-ui.ts:
`installCompactUserMessages` rewrites `UserMessageComponent.prototype.render`
(rail + base01 band, reusing the child Markdown); `installCompactBashCommands`
post-processes `BashExecutionComponent.prototype.render` output instead of
rebuilding it, so streaming/loader/truncation/expansion keep working — it drops
the full-width `─` DynamicBorder rows (strip SGR, then
`plain.length === width && /^─+$/`) and prefixes each line with a
`theme.fg("warning", "▎")` rail (warning = base0A yellow under the
stylix-generated theme in pi/default.nix) over `base16Bg("base01")`.
`BashExecutionComponent` is exported from the package root and used for both live
runs and history rebuilds, so one prototype patch covers both;
`excludeFromContext` (`!!`) is not observable from render output, so `!` and `!!`
render identically. While a command runs, the patch also retargets the `Loader`
on first render (found via `contentContainer.children` + `instanceof`, one-shot
per instance in a WeakMap): its `frames`/`spinnerColorFn`/`messageColorFn` are
TS-private but plain runtime fields — a plain structural view must be used, since
intersecting with `Loader` (which declares them private) collapses the type to
`never`. The loader's own 80ms tick drives both the random cli-spinners dots
variant and the "Running…" shimmer (yellow→orange→red, base0A→09→08 —
`shimmerFrame` in the lib takes optional gradient stops; the default remains the
batch header's cyan/purple), no timer of our own. Spacing is normalized in the
same post-process: output ending in `\n` leaves a blank `outputLines` entry that
stacks with the loader/status row's own leading blank, so blank runs are
collapsed to one and a single trailing blank is appended — the spinner/status row
ends up with one blank line before and after.

## Typecheck + smoke gates (run before committing plugin changes)

`plugins/typecheck.sh` is the gate: it rebuilds the dev `node_modules` of
symlinks into the installed pi and runs `tsc --noEmit`, which is now **clean —
any error it prints is yours**. Runtime never uses that dir (pi's jiti loader
aliases `@earendil-works/*` itself; the nix package ships no node_modules), but
tsc needs real files. The script exists because hand-rolling the symlinks is
error-prone, and one omission is silent and vicious: without
`@earendil-works/pi-ai` on disk, `import type { AssistantMessage }` becomes
`any` and every use site cascades into `TS7006 implicitly has an 'any' type` —
which reads like sloppy code, not a missing symlink. Notes it encodes:
`node_modules/` must be a REAL dir (a symlinked one breaks resolution — the
store is read-only), `@earendil-works/` must be a real dir too (the store's own
`@earendil-works` dir has no `pi-coding-agent`, and `pi-coding-agent` must
resolve to the monorepo root), and every bundled `@earendil-works/*` package is
linked (pi-ai, pi-agent-core, pi-tui, …). Re-run it after a Pi update; it
reads Pi's npm tree from `$PI_CODING_AGENT_MONOREPO` (the dev shell points it at
nixpkgs' `pi-coding-agent`, since the CLI on PATH is Pi-Bolt, which ships no npm
tree) and otherwise from `readlink -f "$(command -v pi)"` minus `/bin/pi`.

**Version skew is silent and expensive**: nixpkgs' `pi-coding-agent` can lag
the Pi that Pi-Bolt bundles (`pkgs/pi-bolt/default.nix`'s `piVersion`). After
the Pi-Bolt 1.3.1 bump the dev shell still had 1.5.2 while the runtime was
1.6.0, so the gate passed on a tree that cannot see the breaking change — two
`readonly string[]` errors only appeared against a real 1.6.0 tree. The script
now prints a warning when they differ; supply a matching tree with
`npm i @earendil-works/pi-coding-agent@<piVersion>` and set
`PI_CODING_AGENT_MONOREPO` to that package root (give it a real
`node_modules/@earendil-works/` of sibling packages and the rest of the npm
hoist, as `typecheck.sh` expects). Do this whenever the Pi-Bolt pin moves. The tracked
`plugins/package.json` (`"type": "module"`) is a typecheck-scope marker only —
never installed; without it NodeNext infers CJS and
`lib/thinking-fold/model-behaviors.ts`'s `import.meta` usage fails with TS1470.

Strict `tsc` finds missing imports that jiti only surfaces as runtime
ReferenceErrors which pi then swallows (renderer fallback / event-handler error
log). When image-history.ts was merged into custom-ui.ts, six dropped imports
(node:crypto/fs/url + lib helpers) silently killed inline image embedding, the
history-entry fallback, and read-row rendering — the TS2304s were the only
signal. Take TS2304s seriously. Scope: tsconfig includes `*.ts` + `lib/**/*.ts`
(the fold was outside the old include — keep new code inside it). When the
include scope changes, regenerate a baseline from the pre-change tree with the
NEW tsconfig (`git archive <base> … plugins | tar -x`, copy `tsconfig.json`,
run the same symlink setup) and diff — otherwise new coverage reads as new
errors.

`smoke.mjs` (tracked) drives the grouping state machine + header renderers
headlessly under `nix run nixpkgs#nodejs -- --experimental-transform-types smoke.mjs`
— the working-tree lib imports run without pi, so renderer changes can be
asserted without a live TUI. It also installs the real fold patch and builds a
real `AssistantMessageComponent` (from the installed pi) around a thinking
message, asserting the row lands as a `RenderedThinkingSection` with no
`MouseRegion` left — the guard for the 0.85 reasoning-fold regression. It MUST be deterministic: **never `await` a fixed
sleep** before asserting on a deferred repaint. The suite is synchronous until
its first `await`, so every `setTimeout(0)` the lib scheduled is backlogged and
drains in one burst there; the repaint chain is nested (`invalidate →
setTimeout → re-render`), so a 10 ms sleep regularly expired between the two
hops and looked like a broken change ("rescan must repaint pre-scan rows…"
threw ~50 % of runs on an untouched tree — agents then chased a phantom
regression). Use the `waitFor(what, predicate, detail)` helper (polls every
5 ms, 2 s cap) for anything async — it waits for the second hop instead of
racing it.

## Debugging pi's TUI headlessly

`script -m advanced -qec "TERM=xterm-256color pi …" --log-timing t.log io.log`
gives byte-level I/O timing of a real pi instance. Limits: a dumb pty never
answers pi's kitty-keyboard negotiation, so app-action keys (ctrl+t etc.) never
fire in the harness — only TUI-global keys (PageUp) and plain typing work;
keybinding bugs need the real terminal. Exit dumps produce huge output bursts
easily mistaken for live repaints — bucket the timing log.
