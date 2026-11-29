// Which git repo a path is in, without starting a process: walk up to `.git`; a linked worktree's `.git` file
// points (gitdir:, then commondir) at the main repo's git dir. All worktrees of one repo share that key.
import { existsSync, readFileSync, statSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';

export type RepoOf = (file: string) => { key: string; root: string; owner: string } | null;

/** The repo a path is in: key is the absolute git common dir, root the worktree, owner the remote's GitHub owner. */
export function gitRepoOf(): RepoOf {
  const cache = new Map<string, ReturnType<RepoOf>>();
  return (file) => {
    for (let dir = dirname(resolve(file)); dir !== dirname(dir); dir = dirname(dir)) {
      if (cache.has(dir)) return cache.get(dir)!;
      const git = join(dir, '.git');
      if (!existsSync(git)) continue;
      let common = git;
      try {
        if (statSync(git).isFile()) {
          const gitdir = resolve(dir, readFileSync(git, 'utf8').match(/gitdir:\s*(.+)/)?.[1]?.trim() ?? '');
          const c = join(gitdir, 'commondir');
          common = existsSync(c) ? resolve(gitdir, readFileSync(c, 'utf8').trim()) : gitdir;
        }
      } catch {
        return null;
      }
      let owner = 'unknown';
      try {
        owner = readFileSync(join(common, 'config'), 'utf8').match(/url\s*=\s*\S*github\.com[:/]([^/\s]+)\//)?.[1] ?? 'unknown';
      } catch {}
      const r = { key: common, root: dir, owner };
      cache.set(dir, r);
      return r;
    }
    return null;
  };
}
