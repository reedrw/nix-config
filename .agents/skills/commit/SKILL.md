---
name: commit
description: Commit current changes following this repo's scope(path) conventions
---
Commit the current changes following this repo's commit conventions.

**Format:** `scope(path): description`

- **scope** — top-level directory: `home-modules`, `nixos-modules`, `pkgs`, `home-configurations`, `nixos-configurations`, `repo`, `actions` (for `.github/workflows`), `AGENTS` (for root `AGENTS.md` — not `treewide`), `treewide`
- **path** — subdir in parens using `/` separators; omit for `treewide` and `AGENTS`
- **description** — lowercase imperative, no period

Examples:
```
home-modules(extra/pi): apply config at runtime
pkgs(alias/lix): use from nixpkgs instead of flake input
treewide: update to 26.05
```

Common verbs: `init`, `init at <version>`, `use <x>`, `add <x>`, `remove <x>`, `fix <x>`, `pin <x>`, `unpin <x>`.

**Before staging anything:**
1. Run `git diff` (unstaged) and `git diff --cached` (already staged) to see all pending changes.
2. For each modified file, read the full diff of that file (`git diff <file>`) to understand exactly what changed within it — do not assume based on filename alone.
3. Based on what you actually read, decide which changes belong together and group them into one or more commits. A single file may contain changes that belong in different commits — use `git add -p <file>` to stage only the relevant hunks.

**Comment and documentation review** — before staging, review the comments you touched:

Comments or documentation changed in the working tree this turn. Re-read every comment and doc block you added or edited and judge each one against the rules below. Review only what you changed this turn - leave pre-existing comments alone.

FIRST, before judging any comment: can the code say it instead? A comment explaining what code does is usually a failure to name things well. Extract a well-named function or introduce an explaining variable, then delete the comment.
  BAD   // Check to see if the employee is eligible for full benefits
        if ((employee.flags & HOURLY_FLAG) && (employee.age > 65))
  GOOD  if (employee.isEligibleForFullBenefits())

KEEP a comment only when it is one of these:
- Legal: copyright and licence notices.
- Informative: states a fact the code cannot, e.g. the format a regex matches.
- Intent: the reason behind the code, when the code itself cannot carry it.
- Warning of consequences: what breaks if someone changes or reuses this.
- TODO: work deliberately deferred.

DELETE a comment when it is any of these:
- Redundant: the code is easier and faster to read than the comment.
- Misleading: it misrepresents what the code actually does.
- Noise: "The name." / "The version." - restates the declaration below it.
- Replaceable by code: a function name or an explaining variable would carry it.
- Attribution or byline: who added or changed this. Version control knows.
- Commented-out code: delete it. Version control knows.
- Nonlocal: systemwide information attached to a local piece of code.
- Too much information: historical discussion, irrelevant detail, rationale for a choice already settled.
- Inobvious connection: the reader cannot tell what the comment is talking about.
- Function header on a short function: a well-chosen name beats it.

Style for the ones that survive: present tense, plain spoken language, one line beats three. No usage or caller notes. Doctests stay, their prose intro does not.

Fix what fails, then stop. If every comment you touched already passes, say so in one line and stop.

**Staging:** Stage files individually by name (`git add <file>`), or by hunk (`git add -p <file>`) when a file contains changes for multiple commits. Never use `git add .` or `git add -A`. If you haven't read a file's diff yet, read it before staging it.

**Commit message:** `scope(path): description` subject line. A body is allowed when useful, but skip it when the change already explains itself.

If there are many unrelated changes across files, make multiple smaller commits rather than one large one.

**Before running `git commit`:** Draft the commit message(s), then show the user the proposed message and ask for approval. Only proceed with the commit after explicit approval. If the user requests changes to the message, revise and ask again. Never push without being asked.
