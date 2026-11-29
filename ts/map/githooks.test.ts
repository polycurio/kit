import { expect, test } from 'bun:test';
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { hooksDir, install, MARK, uninstall, worktrees } from './githooks';

const git = (cwd: string, ...args: string[]) => {
  const r = Bun.spawnSync(['git', '-C', cwd, ...args], { stdout: 'pipe', stderr: 'pipe', env: { ...process.env, GIT_AUTHOR_NAME: 't', GIT_AUTHOR_EMAIL: 't', GIT_COMMITTER_NAME: 't', GIT_COMMITTER_EMAIL: 't' } });
  if (r.exitCode !== 0) throw new Error(r.stderr.toString());
  return r.stdout.toString().trim();
};

function repo() {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'kit-hooks-')));
  git(root, 'init', '-q', '-b', 'main');
  return { root, queue: join(root, '..', `${root.split('/').pop()}.queue`) };
}
const commit = (root: string, file: string, text = 'x') => {
  mkdirSync(join(root, file, '..'), { recursive: true });
  writeFileSync(join(root, file), text);
  git(root, 'add', '.');
  git(root, 'commit', '-q', '-m', file);
  return git(root, 'rev-parse', 'HEAD');
};
const lines = (queue: string) => (existsSync(queue) ? readFileSync(queue, 'utf8').trim().split('\n').map((l) => JSON.parse(l)) : []);

test('should install all three hooks into the common git dir and queue a full refresh for the first commit', () => {
  const r = repo();
  expect(install(r.root, r.queue).installed).toEqual(['post-commit', 'post-merge', 'post-checkout']);
  commit(r.root, 'a/x.ts');
  expect(lines(r.queue)).toEqual([{ root: r.root, full: true }]);
});

test('should queue the commit range for a later commit', () => {
  const r = repo();
  const first = commit(r.root, 'a/x.ts');
  install(r.root, r.queue);
  const second = commit(r.root, 'b/y.ts');
  expect(lines(r.queue)).toEqual([{ root: r.root, from: first, to: second }]);
});

test('should queue a branch switch but not a file checkout or a switch to the same commit', () => {
  const r = repo();
  const first = commit(r.root, 'a/x.ts');
  git(r.root, 'branch', 'other');
  const second = commit(r.root, 'b/y.ts');
  install(r.root, r.queue);
  git(r.root, 'checkout', '-q', 'other');
  git(r.root, 'checkout', '-q', 'main', '--', 'b/y.ts');
  git(r.root, 'checkout', '-q', '-b', 'third');
  expect(lines(r.queue)).toEqual([{ root: r.root, from: second, to: first }]);
});

test('should queue the range a merge brought in', () => {
  const r = repo();
  commit(r.root, 'a/x.ts');
  git(r.root, 'checkout', '-q', '-b', 'side');
  const side = commit(r.root, 'b/y.ts');
  git(r.root, 'checkout', '-q', 'main');
  const before = git(r.root, 'rev-parse', 'HEAD');
  install(r.root, r.queue);
  git(r.root, 'merge', '-q', '--ff-only', 'side');
  expect(lines(r.queue)).toEqual([{ root: r.root, from: before, to: side }]);
});

test('should chain onto an existing hook before its final exit, leave other hooks alone and install only once', () => {
  const r = repo();
  const dir = join(r.root, '.git/hooks');
  writeFileSync(join(dir, 'post-commit'), '#!/bin/bash\necho mine\nexit 0\n');
  writeFileSync(join(dir, 'pre-push'), '#!/bin/sh\necho push\n');
  install(r.root, r.queue);
  install(r.root, r.queue);
  const text = readFileSync(join(dir, 'post-commit'), 'utf8').split('\n');
  expect(text[0]).toBe('#!/bin/bash');
  expect(text[1]).toBe('echo mine');
  expect(text[2]).toContain(MARK);
  expect(text[3]).toBe('exit 0');
  expect(text.filter((l) => l.includes(MARK))).toHaveLength(1);
  expect(readFileSync(join(dir, 'pre-push'), 'utf8')).toBe('#!/bin/sh\necho push\n');
});

test('should skip an existing hook that is not a shell script', () => {
  const r = repo();
  writeFileSync(join(r.root, '.git/hooks/post-merge'), '#!/usr/bin/env python3\nprint(1)\n');
  const res = install(r.root, r.queue);
  expect(res.skipped).toEqual([{ hook: 'post-merge', why: 'the existing hook is not a shell script' }]);
  expect(readFileSync(join(r.root, '.git/hooks/post-merge'), 'utf8')).toBe('#!/usr/bin/env python3\nprint(1)\n');
});

test('should honour core.hooksPath outside the repo, and refuse one inside it', () => {
  const r = repo();
  const shared = realpathSync(mkdtempSync(join(tmpdir(), 'kit-shared-hooks-')));
  git(r.root, 'config', 'core.hooksPath', shared);
  expect(hooksDir(r.root)).toBe(shared);
  expect(install(r.root, r.queue).installed).toHaveLength(3);
  expect(existsSync(join(shared, 'post-commit'))).toBe(true);
  git(r.root, 'config', 'core.hooksPath', '.githooks');
  const res = install(r.root, r.queue);
  expect(res.installed).toEqual([]);
  expect(res.skipped[0]!.why).toContain('inside the repo');
});

test('should share the hooks with a linked worktree and queue changes from it with its own root', () => {
  const r = repo();
  commit(r.root, 'a/x.ts');
  install(r.root, r.queue);
  const wt = `${r.root}-wt`;
  git(r.root, 'worktree', 'add', '-q', wt, '-b', 'wt');
  expect(worktrees(r.root)).toEqual([r.root, wt]);
  expect(lines(r.queue).at(-1)).toEqual({ root: wt, full: true });
});

test('should remove only its own lines, and delete a hook it created', () => {
  const r = repo();
  const dir = join(r.root, '.git/hooks');
  writeFileSync(join(dir, 'post-commit'), '#!/bin/sh\necho mine\n');
  chmodSync(join(dir, 'post-commit'), 0o755);
  install(r.root, r.queue);
  expect(uninstall(r.root).sort()).toEqual(['post-checkout', 'post-commit', 'post-merge']);
  expect(readFileSync(join(dir, 'post-commit'), 'utf8')).toBe('#!/bin/sh\necho mine\n');
  expect(existsSync(join(dir, 'post-merge'))).toBe(false);
  expect(uninstall(r.root)).toEqual([]);
});

test('should never fail the git command when the queue cannot be written', () => {
  const r = repo();
  install(r.root, '/nonexistent/dir/queue');
  expect(() => commit(r.root, 'a/x.ts')).not.toThrow();
});
