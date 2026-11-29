// Git hooks for the code map (metis docs/designs/code-map.md, T9): post-commit, post-merge and post-checkout each
// run `git-hook`, which only appends a line to the queue. Installed once per repo (worktrees share the common git
// dir's hooks), honouring core.hooksPath, chained onto any hook already there, and removable line by line.
import { chmodSync, existsSync, mkdirSync, readFileSync, unlinkSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join, relative, resolve } from 'node:path';

export const HOOKS = ['post-commit', 'post-merge', 'post-checkout'] as const;
export const MARK = '# polycurio code map';
export const SCRIPT = join(import.meta.dir, 'git-hook');

export type GitOut = (root: string, args: string[]) => string | null;
const gitOut: GitOut = (root, args) => {
  const r = Bun.spawnSync(['git', '-C', root, ...args], { stdout: 'pipe', stderr: 'ignore' });
  return r.exitCode === 0 ? r.stdout.toString().trim() : null;
};

/** Where git looks for this repo's hooks: core.hooksPath if set, else the common git dir's hooks. */
export function hooksDir(root: string, git: GitOut = gitOut): string | null {
  const set = git(root, ['config', '--get', 'core.hooksPath']);
  if (set) return resolve(root, set.replace(/^~(?=\/|$)/, homedir()));
  const common = git(root, ['rev-parse', '--path-format=absolute', '--git-common-dir']);
  return common ? join(common, 'hooks') : null;
}

const q = (s: string) => `'${s.replace(/'/g, `'\\''`)}'`;
export const hookLine = (queue: string, hook: string, script = SCRIPT) =>
  `[ -x ${q(script)} ] && ${q(script)} ${q(queue)} ${hook} "$@" || true ${MARK}`;
const SHELL = /^#!.*\b(sh|bash|zsh|dash|ksh)\b/;

export type InstallResult = { dir: string | null; installed: string[]; skipped: { hook: string; why: string }[] };

export function install(root: string, queue: string, o: { script?: string; git?: GitOut } = {}): InstallResult {
  const dir = hooksDir(root, o.git);
  const all = (why: string): InstallResult => ({ dir, installed: [], skipped: HOOKS.map((hook) => ({ hook, why })) });
  if (!dir) return all('not a git repo');
  const rel = relative(root, dir);
  if (!rel.startsWith('..') && rel !== '.git' && !rel.startsWith('.git/')) return all(`core.hooksPath ${rel} is inside the repo, so its hooks are tracked files`);
  mkdirSync(dir, { recursive: true });
  const res: InstallResult = { dir, installed: [], skipped: [] };
  for (const hook of HOOKS) {
    const file = join(dir, hook);
    const line = hookLine(queue, hook, o.script);
    if (!existsSync(file)) {
      writeFileSync(file, `#!/bin/sh\n${line}\n`);
      chmodSync(file, 0o755);
      res.installed.push(hook);
      continue;
    }
    const lines = readFileSync(file, 'utf8').split('\n').filter((l) => !l.includes(MARK));
    if (!SHELL.test(lines[0] ?? '')) {
      res.skipped.push({ hook, why: 'the existing hook is not a shell script' });
      continue;
    }
    while (lines.length > 1 && !lines.at(-1)!.trim()) lines.pop();
    const last = lines.at(-1)!.trim();
    if (lines.length > 1 && /^exit\b/.test(last)) lines.splice(lines.length - 1, 0, line);
    else lines.push(line);
    writeFileSync(file, lines.join('\n') + '\n');
    res.installed.push(hook);
  }
  return res;
}

/** Removes only the code map's lines; a hook left with nothing but its #! line is deleted. */
export function uninstall(root: string, o: { git?: GitOut } = {}): string[] {
  const dir = hooksDir(root, o.git);
  if (!dir) return [];
  const removed: string[] = [];
  for (const hook of HOOKS) {
    const file = join(dir, hook);
    if (!existsSync(file)) continue;
    const text = readFileSync(file, 'utf8');
    if (!text.includes(MARK)) continue;
    const lines = text.split('\n').filter((l) => !l.includes(MARK));
    if (lines.filter((l) => l.trim()).length <= 1 && SHELL.test(lines[0] ?? '')) unlinkSync(file);
    else writeFileSync(file, lines.join('\n'));
    removed.push(hook);
  }
  return removed;
}

/** Every worktree of the repo at root (the main one first), for a first full refresh. */
export function worktrees(root: string, git: GitOut = gitOut): string[] {
  return (git(root, ['worktree', 'list', '--porcelain']) ?? '').split('\n').flatMap((l) => (l.startsWith('worktree ') ? [l.slice(9)] : []));
}
