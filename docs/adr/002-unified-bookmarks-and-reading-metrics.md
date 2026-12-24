# ADR-002: Unified `bookmarks` Table & `BookReadingMetrics`

- **Status:** Accepted
- **Date:** 2026-12-23

## Context
Displaying audio synthesis percentage (`completedBatches / totalBatches`) on main Library cards confused users. Adding ad-hoc furthest-progress columns directly onto `books` risked duplicating jump-to-position logic once manual bookmarks and highlights were introduced.

## Decision
1. Store all bookmarks in a single SQLite `bookmarks` table distinguished by `kind` (`auto_furthest`, `manual`, future `highlight`). The single automatic progress bookmark per book uses deterministic primary key `'auto_furthest:<bookId>'`.
2. Route all jump actions (returning to furthest point, opening a saved bookmark, resuming) through a single `jumpToBookmark()` path.
3. Compute total book progress and current chapter progress in one pure value object (`BookReadingMetrics`), moving technical synthesis metrics to `Estadísticas técnicas` (Stats for nerds).

## Consequences
- Zero duplicate navigation code and no schema rewrites for future highlights or sleep-timer snapshots.
- Manual backward override of `auto_furthest` must also update `last_batch_index` / playback position so stale playback checkpoints cannot immediately overwrite it.
