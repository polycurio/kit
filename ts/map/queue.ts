// The refresh queue (metis docs/designs/code-map.md, T3): git hooks only append a line and return; an idle job
// renames the file, so lines appended meanwhile start a new one, then re-derives what each line names.
import { appendFileSync, existsSync, readFileSync, renameSync, unlinkSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { gitAsync, refresh, type AsyncGit, type RefreshOptions } from './purpose';
import { gitRepoOf, type RepoOf } from './repo';
import type { MapStore } from './store';

/** One trigger: changed paths, a range of commits to diff, or everything (`full`), in one worktree. */
export type QueueLine = { root: string; paths?: string[]; from?: string; to?: string; full?: boolean };

export function enqueue(file: string, line: QueueLine) {
  appendFileSync(file, JSON.stringify(line) + '\n');
}

const parse = (text: string): QueueLine[] =>
  text.split('\n').flatMap((l) => {
    try {
      const d = JSON.parse(l);
      return d && typeof d.root === 'string' ? [d as QueueLine] : [];
    } catch {
      return [];
    }
  });

/** The lines to work on. A drain left over from a stopped or crashed run is finished first; otherwise the queue is
 *  renamed aside, so hooks that append from now on write a fresh queue. */
export function take(file: string): QueueLine[] {
  const draining = `${file}.draining`;
  if (!existsSync(draining)) {
    try {
      renameSync(file, draining);
    } catch {
      return [];
    }
  }
  try {
    return parse(readFileSync(draining, 'utf8'));
  } catch {
    return [];
  }
}

type Group = { root: string; full: boolean; paths: Set<string>; ranges: [string, string][] };

function group(lines: QueueLine[]): Group[] {
  const by = new Map<string, Group>();
  for (const l of lines) {
    const g = by.get(l.root) ?? by.set(l.root, { root: l.root, full: false, paths: new Set(), ranges: [] }).get(l.root)!;
    if (l.full) g.full = true;
    for (const p of l.paths ?? []) g.paths.add(p);
    if (l.from && l.to && l.from !== l.to) g.ranges.push([l.from, l.to]);
  }
  return [...by.values()];
}

const back = (g: Group): QueueLine[] => [
  { root: g.root, full: g.full || undefined, paths: [...g.paths] },
  ...g.ranges.map(([from, to]) => ({ root: g.root, from, to })),
];

/** The idle job that drains the queue: one worktree at a time, stopping between worktrees when he comes back. What
 *  is left goes back to the drain file for the next step. A range git cannot diff refreshes the whole worktree. Git
 *  runs without holding the thread. */
export function refreshJob(d: { store: MapStore; queue: string; repoOf?: RepoOf; git?: AsyncGit } & Omit<RefreshOptions, 'git' | 'files'>) {
  const repoOf = d.repoOf ?? gitRepoOf();
  const ops = d.git ?? gitAsync;
  const draining = `${d.queue}.draining`;
  return {
    name: 'code-map',
    async step(signal: { stopped(): boolean }): Promise<boolean> {
      const groups = group(take(d.queue));
      while (groups.length) {
        if (signal.stopped()) {
          writeFileSync(`${draining}.tmp`, groups.flatMap(back).map((l) => JSON.stringify(l)).join('\n') + '\n');
          renameSync(`${draining}.tmp`, draining);
          return true;
        }
        const g = groups.shift()!;
        const repo = repoOf(join(g.root, '_'));
        if (!repo) continue;
        let changed: string[] | 'full' = g.full ? 'full' : [...g.paths];
        for (const [from, to] of g.ranges) {
          if (changed === 'full') break;
          const files = await ops.diff(g.root, from, to);
          if (files) changed.push(...files);
          else changed = 'full';
        }
        try {
          const files = changed === 'full' ? await ops.files(g.root) : undefined;
          refresh(d.store, repo.key, g.root, changed, { adrDirs: d.adrDirs, skillDirs: d.skillDirs, home: d.home, files });
        } catch (e) {
          console.error(`code-map refresh of ${g.root} failed:`, (e as Error).message);
        }
      }
      try {
        unlinkSync(draining);
      } catch {}
      return existsSync(d.queue);
    },
  };
}
