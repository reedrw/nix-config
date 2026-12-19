// sudo-guard: a polkit-prompt fence for the bash tool.
//
// A single approved polkit prompt gets read by the agent as "sudo works
// here", and it keeps running elevated commands until the operator types
// their password over and over. This fence blocks the FIRST sudo/run0 call
// of the session before it spawns — so no prompt reaches the operator for
// it — with a reason that discourages elevation and asks for a justification
// and batching. The retry is allowed through: a command that genuinely needs
// root should run; the point is to make the agent earn each prompt, not to
// ban root outright.
//
// Detection mirrors nix-comma's /nix/store fence: heredoc bodies and quoted
// strings are stripped first, so a command that merely MENTIONS sudo (in a
// script it writes, a quoted pattern) isn't mistaken for an elevation.
// Over-blocking is deliberate and cheap: the warn-once state means the only
// cost of a false positive is one blocked attempt the agent retries.

import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const MARKER = "[sudo-guard]";

// Body runs from the <<[-]'DELIM' marker line to the line that is just the
// delimiter (leading tabs allowed — bash strips them for <<-). Unmatched or
// never-terminated bodies are left in place — the fallback then over-blocks
// at worst, never under-blocks a real elevation.
const HEREDOC_BODY = /<<-?\s*['"]?(\w+)['"]?[^\n]*\n[\s\S]*?\n[ \t]*\1[ \t]*(?:\n|$)/g;
const QUOTED_STRING = /'(?:[^'\\]|\\.)*'|"(?:[^"\\]|\\.)*"/g;
const ELEVATION_TOKEN = /\b(?:sudo|run0)\b/;

function usesElevation(command: string): boolean {
	for (const segment of command.split(/[;&|]+/)) {
		// Strip heredoc bodies first (they can contain quotes and sudo-looking
		// text that is data, not a command), then quoted substrings, so
		// patterns that merely mention sudo (`rg 'sudo' log`) aren't flagged.
		const bare = segment.replace(HEREDOC_BODY, "\n").replace(QUOTED_STRING, " ");
		if (ELEVATION_TOKEN.test(bare)) return true;
	}
	return false;
}

export default function sudoGuardExtension(pi: ExtensionAPI) {
	// True once the fence has blocked an elevation this session; later sudo
	// calls pass through so a genuinely needed command can retry.
	let elevationWarned = false;

	pi.on("tool_call", async (event) => {
		if (event.toolName !== "bash" || elevationWarned) return undefined;
		const command = String((event.input as { command?: unknown }).command ?? "");
		if (!usesElevation(command)) return undefined;
		elevationWarned = true;
		return {
			block: true,
			reason: `${MARKER} sudo/run0 makes the operator type their polkit password, and one approval is not standing permission — do not chain more elevated commands off it. First check a non-root path: journalctl, read-only systemctl verbs, nix eval, and ordinary file reads need no elevation. If this command genuinely needs root: state why in your message, batch every elevated command you need into this one call, then re-run it — the retry is allowed through.`,
		};
	});
}
