// Sort pi's /model selector by most recently used.
//
// pi's built-in ModelSelectorComponent sorts by current model, default model,
// then provider name, with no extension event for ordering; this patches
// ModelSelectorComponent.prototype.sortModels — the loader's jiti alias table
// resolves @earendil-works/pi-coding-agent to pi's own module instance, so the
// patch reaches the real class. The replacement keeps the current model pinned
// first and orders the rest by recency; never-used models fall back to
// provider/id order. The `/model <prefix>` popup gets the same treatment via
// ctx.ui.addAutocompleteProvider().
//
// Usage is tracked on model_select and seeded from ctx.model at session_start;
// history persists in extension-data/recent-models.json. /reload creates a
// fresh module instance, so recency state lives on globalThis.

import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import {
	ModelSelectorComponent,
	type ExtensionAPI,
	type ExtensionContext,
} from "@earendil-works/pi-coding-agent";

const agentDir = process.env.PI_CODING_AGENT_DIR || join(homedir(), ".pi", "agent");
const stateFile = join(agentDir, "extension-data", "recent-models.json");
const MAX_ENTRIES = 500;

interface SelectorItem {
	provider: string;
	id: string;
	model: { provider: string; id: string };
}

interface SortableSelector {
	currentModel?: { provider: string; id: string } | undefined;
	sortModels(models: SelectorItem[]): SelectorItem[];
	[key: string]: unknown;
}

interface RecentModelsState {
	recency: Map<string, number>;
	loaded: boolean;
}

const GLOBAL_KEY = "__piRecentModels";
const g = globalThis as typeof globalThis & { [GLOBAL_KEY]?: RecentModelsState };
const state: RecentModelsState = (g[GLOBAL_KEY] ??= { recency: new Map(), loaded: false });

const prototype = ModelSelectorComponent.prototype as unknown as SortableSelector;

function modelKey(provider: string, id: string): string {
	return `${provider}/${id}`;
}

function loadFromDisk(): void {
	if (state.loaded) return;
	state.loaded = true;
	if (!existsSync(stateFile)) return;
	try {
		// Stored most-recent-first; replay oldest-first so Map.set leaves the
		// newest timestamp per key.
		const entries = JSON.parse(readFileSync(stateFile, "utf8")) as Array<{ key: string; ts: number }>;
		for (const entry of [...entries].reverse()) {
			if (typeof entry?.key === "string" && typeof entry?.ts === "number") {
				state.recency.set(entry.key, entry.ts);
			}
		}
	} catch {
		// Corrupt state: start empty.
	}
}

function persist(): void {
	const entries = [...state.recency.entries()]
		.sort((a, b) => b[1] - a[1])
		.slice(0, MAX_ENTRIES)
		.map(([key, ts]) => ({ key, ts }));
	mkdirSync(join(agentDir, "extension-data"), { recursive: true });
	writeFileSync(stateFile, JSON.stringify(entries, null, "\t") + "\n");
}

function noteUsage(provider: string, id: string): void {
	loadFromDisk();
	state.recency.set(modelKey(provider, id), Date.now());
	persist();
}

function installSort(): void {
	// The prototype survives /reload; only patch once per process.
	if (prototype.__piRecentModelsSorted === true) return;
	prototype.__piRecentModelsSorted = true;
	prototype.sortModels = function (models: SelectorItem[]) {
		loadFromDisk();
		const current = this.currentModel;
		const sorted = [...models];
		sorted.sort((a, b) => {
			const aCurrent = !!current && current.provider === a.model.provider && current.id === a.model.id;
			const bCurrent = !!current && current.provider === b.model.provider && current.id === b.model.id;
			if (aCurrent !== bCurrent) return aCurrent ? -1 : 1;
			const aTs = state.recency.get(modelKey(a.provider, a.id)) ?? 0;
			const bTs = state.recency.get(modelKey(b.provider, b.id)) ?? 0;
			if (aTs !== bTs) return bTs - aTs;
			return a.provider.localeCompare(b.provider) || a.id.localeCompare(b.id);
		});
		return sorted;
	};
}

/**
 * Reorder autocomplete items (value = "provider/modelId") so recently used
 * models come first; items with no recorded usage keep their relative order
 * at the end (the built-in provider's fuzzy-score order). Stable and
 * non-mutating.
 */
export function reorderItemsByRecency<T extends { value: string }>(items: T[]): T[] {
	loadFromDisk();
	const used: Array<{ item: T; ts: number }> = [];
	const unused: T[] = [];
	for (const item of items) {
		const ts = state.recency.get(item.value) ?? 0;
		if (ts > 0) used.push({ item, ts });
		else unused.push(item);
	}
	used.sort((a, b) => b.ts - a.ts);
	return [...used.map((entry) => entry.item), ...unused];
}

function installAutocompleteSort(ctx: ExtensionContext): void {
	ctx.ui.addAutocompleteProvider((current) => ({
		async getSuggestions(lines, cursorLine, cursorCol, options) {
			const result = await current.getSuggestions(lines, cursorLine, cursorCol, options);
			if (!result || options.force) return result;
			// Mirror the built-in command-argument detection: only reorder the
			// `/model <prefix>` popup, never command-name or path completion.
			const commandText = (lines[cursorLine] ?? "").slice(0, cursorCol).trimStart();
			if (!commandText.startsWith("/model ")) return result;
			return { ...result, items: reorderItemsByRecency(result.items) };
		},
		applyCompletion(lines, cursorLine, cursorCol, item, prefix) {
			return current.applyCompletion(lines, cursorLine, cursorCol, item, prefix);
		},
		shouldTriggerFileCompletion(lines, cursorLine, cursorCol) {
			return current.shouldTriggerFileCompletion?.(lines, cursorLine, cursorCol) ?? true;
		},
	}));
}

export default function (pi: ExtensionAPI) {
	installSort();

	pi.on("model_select", async (event) => {
		noteUsage(event.model.provider, event.model.id);
	});

	pi.on("session_start", async (_event, ctx) => {
		// The session's active model is the one in use right now.
		if (ctx.model) noteUsage(ctx.model.provider, ctx.model.id);
		if (ctx.mode === "tui") installAutocompleteSort(ctx);
	});
}