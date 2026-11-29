// Which area a note is for (metis docs/designs/code-map.md, T5): a folder names itself, a file its folder. The repo
// root is never an area, and a path outside a git repo has none.
import { statSync } from 'node:fs';
import { dirname, relative, resolve } from 'node:path';
import { gitRepoOf, type RepoOf } from './repo';

export type AreaAt = { repo: string; root: string; area: string; name: string };

/** name: the repo's own folder name (the main worktree's), for showing the area to him. */
export function areaAt(path: string, cwd: string, repoOf: RepoOf = gitRepoOf()): AreaAt | { error: string } {
  const abs = resolve(cwd, path);
  let dir = abs;
  try {
    if (!statSync(abs).isDirectory()) dir = dirname(abs);
  } catch {
    return { error: `${path} does not exist` };
  }
  const r = repoOf(resolve(dir, '_'));
  if (!r) return { error: `${path} is not in a git repo` };
  const area = relative(r.root, dir);
  if (!area) return { error: 'the repo root is never an area: its CLAUDE.md already says what the repo is for' };
  const name = r.key.endsWith('/.git') ? r.key.slice(0, -5).split('/').pop()! : r.root.split('/').pop()!;
  return { repo: r.key, root: r.root, area, name };
}
