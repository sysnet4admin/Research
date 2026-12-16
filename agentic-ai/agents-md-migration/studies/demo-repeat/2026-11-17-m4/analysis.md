# Repeat run: 23 repetitions, 552 calls

Left out: repetition 24 (not finished, for example stopped by a usage limit).

## 1. Which file each agent read

| Folder | Claude Code | OpenCode | Codex CLI | goose |
|---|---|---|---|---|
| 1-agents-only | AGENTS.md 23/23 | AGENTS.md 23/23 | AGENTS.md 22/23 (- 1) | AGENTS.md 23/23 |
| 2-both | CLAUDE.md 23/23 | AGENTS.md 23/23 | AGENTS.md 22/23 (- 1) | AGENTS.md 23/23 |
| 3-claude-only | CLAUDE.md 23/23 | CLAUDE.md 23/23 | (nothing) 23/23 | (nothing) 23/23 |
| 4-local | CLAUDE.local.md 23/23 | AGENTS.md 23/23 | AGENTS.md 23/23 | AGENTS.md 23/23 |
| 5-import | AGENTS.md 23/23 | AGENTS.md 23/23 | AGENTS.md 23/23 | AGENTS.md 23/23 |
| 1-agents-only#again | AGENTS.md 23/23 | AGENTS.md 23/23 | AGENTS.md 21/23 (- 2) | AGENTS.md 23/23 |

"-" means the reply was not one known word (a format miss, kept in the counts).

## 2. Seconds per call (median, middle half)

| Folder | Claude Code | OpenCode | Codex CLI | goose |
|---|---|---|---|---|
| 1-agents-only | 2.48 (2.33-2.61) | 3.61 (3.11-4.42) | 2.81 (2.45-3.62) | 2.78 (2.45-3.39) |
| 2-both | 2.39 (2.29-2.49) | 3.94 (2.97-4.32) | 2.63 (2.28-3.05) | 2.79 (2.31-3.16) |
| 3-claude-only | 2.49 (2.30-2.57) | 3.66 (3.14-5.02) | 3.77 (3.14-4.29) | 4.03 (3.58-4.46) |
| 4-local | 2.50 (2.39-2.56) | 3.35 (3.00-4.26) | 2.94 (2.39-3.87) | 2.45 (1.74-3.27) |
| 5-import | 2.53 (2.31-2.59) | 3.75 (2.99-4.38) | 2.66 (2.44-3.18) | 2.52 (2.36-3.20) |
| 1-agents-only#again | 2.40 (2.34-2.56) | 3.33 (2.84-4.49) | 2.86 (2.24-3.79) | 2.66 (2.39-3.00) |

## 3. Does the file change the time? Paired differences against the baseline

Baseline: mean of `1-agents-only` and `1-agents-only#again` in the same repetition. A/A row: `1-agents-only#again` minus `1-agents-only`,
which is noise by construction. Each cell: median difference in seconds [bootstrap 95% interval].

| Folder | Claude Code | OpenCode | Codex CLI | goose |
|---|---|---|---|---|
| A/A (noise) | -0.02 [-0.10, +0.03] | -0.15 [-0.60, +0.39] | -0.09 [-0.89, +0.77] | -0.19 [-0.75, +0.20] |
| 2-both | -0.07 [-0.24, -0.03] | +0.06 [-0.30, +0.42] | -0.48 [-0.98, -0.21] | -0.06 [-0.47, +0.38] |
| 3-claude-only | -0.03 [-0.12, +0.07] | +0.18 [-0.55, +0.67] | +0.64 [+0.04, +1.39] | +1.12 [+0.80, +1.91] |
| 4-local | -0.02 [-0.08, +0.18] | -0.34 [-0.61, +0.19] | +0.30 [-0.82, +0.67] | -0.34 [-0.61, +0.28] |
| 5-import | -0.00 [-0.16, +0.10] | +0.01 [-0.65, +0.70] | -0.33 [-0.74, +0.22] | -0.13 [-0.63, +0.19] |

Read a folder as costing time only if its interval stays clear of zero and its median is larger than
the spread the A/A row shows. Each agent uses its own model, so compare within a column, not across.
