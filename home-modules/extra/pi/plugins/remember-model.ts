// Remember the last model/provider AND thinking level (reasoning effort)
// used, and restore them at startup and on /new and /clear.
//
// pi's own "save as startup default" writes settings.json, which home-manager
// manages declaratively and resets on every switch; this persists the last
// selections to a mutable state file instead, applying them on the next
// interactive startup and on every fresh session (/new, /clear), falling back
// silently to the settings defaults when the state file is missing, corrupt,
// or the model no longer exists. Session switch flows (/resume, /fork) are
// untouched: they restore the session's own model and level.
//
// Two pi behaviors need care around thinking_level_select:
//   - A model switch applies the per-model or global default thinking level
//     and emits thinking_level_select immediately BEFORE model_select; that
//     is not the user's effort choice, so the handler defers the write by one
//     microtask and bails when a model_select arrives in between.
//   - setThinkingLevel clamps to the model's capabilities, so re-applying the
//     saved level at session_start is flagged to skip the save — otherwise a
//     clamp would overwrite the remembered preference.

import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import type { ThinkingLevel } from "@earendil-works/pi-agent-core";

const agentDir = process.env.PI_CODING_AGENT_DIR || join(homedir(), ".pi", "agent");
const stateFile = join(agentDir, "extension-data", "remember-model.json");

const THINKING_LEVELS: readonly string[] = ["off", "minimal", "low", "medium", "high", "xhigh", "max"];

interface SavedState {
	provider: string;
	modelId: string;
	thinkingLevel?: ThinkingLevel;
}

function readRaw(): Partial<SavedState> {
	try {
		return JSON.parse(readFileSync(stateFile, "utf8")) as Partial<SavedState>;
	} catch {
		// Missing or corrupt state: fall back to the settings defaults.
		return {};
	}
}

function loadSaved(): SavedState | undefined {
	const raw = readRaw();
	if (typeof raw.provider !== "string" || typeof raw.modelId !== "string") return undefined;
	return {
		provider: raw.provider,
		modelId: raw.modelId,
		thinkingLevel:
			typeof raw.thinkingLevel === "string" && THINKING_LEVELS.includes(raw.thinkingLevel)
				? (raw.thinkingLevel as ThinkingLevel)
				: undefined,
	};
}

function writeState(patch: Partial<SavedState>): void {
	mkdirSync(join(agentDir, "extension-data"), { recursive: true });
	writeFileSync(stateFile, JSON.stringify({ ...readRaw(), ...patch }, null, "\t") + "\n");
}

export default function (pi: ExtensionAPI) {
	// Counts model_select events so the thinking handler can tell the user's
	// level choice apart from a level a model switch re-applied.
	let modelSelectCount = 0;
	// Set while session_start re-applies the saved level, so the event it
	// fires does not rewrite what was just read.
	let applyingSaved = false;

	pi.on("model_select", async (event) => {
		// "restore" fires on /resume etc. — the session's own model, not a choice.
		if (event.source === "restore") return;
		modelSelectCount++;
		writeState({ provider: event.model.provider, modelId: event.model.id });
	});

	pi.on("thinking_level_select", (event) => {
		const countAtQueue = modelSelectCount;
		const skip = applyingSaved;
		// Defer one microtask: a model switch emits thinking_level_select right
		// before model_select; if one follows, this level came from the switch's
		// own defaults, not from the user.
		queueMicrotask(() => {
			if (skip || modelSelectCount !== countAtQueue) return;
			writeState({ thinkingLevel: event.level });
		});
	});

	// Override the startup default AND fresh sessions (/new, /clear); session
	// switches (/resume, /fork, /reload) manage their own model.
	pi.on("session_start", async (event, ctx) => {
		if (event.reason !== "startup" && event.reason !== "new") return;
		const saved = loadSaved();
		if (!saved) return;
		if (ctx.model?.id !== saved.modelId || ctx.model.provider !== saved.provider) {
			const model = ctx.modelRegistry.find(saved.provider, saved.modelId);
			if (model) {
				const ok = await pi.setModel(model);
				if (!ok && ctx.hasUI) {
					ctx.ui.notify(`remember-model: ${saved.provider}/${saved.modelId} has no API key; using the default`, "warning");
				}
			}
			// catalog changed; keep the settings default model
		}
		// Applied even when the model fell back to the settings default (pi's own
		// transcript restore does the same); setThinkingLevel clamps it to the
		// current model's capabilities.
		if (saved.thinkingLevel) {
			applyingSaved = true;
			try {
				pi.setThinkingLevel(saved.thinkingLevel);
			} finally {
				applyingSaved = false;
			}
		}
	});
}