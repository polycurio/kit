import { expect, test } from 'bun:test';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { git, gitAsync, type Git } from './purpose';
import { enqueue, refreshJob, take } from './queue';
import type { RepoOf } from './repo';
import { openMap } from './store';

const go = { stopped: () => false };

function setup(files: Record<string, string>, git?: Partial<Git>) {
  const base = mkdtempSync(join(tmpdir(), 'kit-queue-'));
  const root = join(base, 'wt');
  for (const [f, text] of Object.entries(files)) {
    mkdirSync(dirname(join(root, f)), { recursive: true });
    writeFileSync(join(root, f), text);
  }
  const queue = join(base, 'queue');
  const map = openMap(join(base, 'map.db'));
  const repoOf: RepoOf = (f) => (f.startsWith(root + '/') ? { key: 'repo', root, owner: 'acme' } : null);
  const g: Git = { files: () => Object.keys(files), diff: () => null, ...git };
  return { root, queue, map, job: refreshJob({ store: map, queue, repoOf, git: g }) };
}

test('should do nothing and report no more work when the queue is empty', async () => {
  const s = setup({});
  expect(await s.job.step(go)).toBe(false);
});

test('should re-derive the paths a queued line names', async () => {
  const s = setup({ 'a/README.md': '# A\n\nThe a part.' });
  enqueue(s.queue, { root: s.root, paths: ['a/README.md'] });
  expect(await s.job.step(go)).toBe(false);
  expect(s.map.lookup('repo', 'a/x')?.purpose?.text).toBe('A: The a part.');
  expect(existsSync(s.queue) || existsSync(`${s.queue}.draining`)).toBe(false);
});

test('should keep lines appended during a drain for the next step', async () => {
  const s = setup({ 'a/README.md': '# A\n\nOne.', 'b/README.md': '# B\n\nTwo.' });
  enqueue(s.queue, { root: s.root, paths: ['a/README.md'] });
  const lines = take(s.queue);
  enqueue(s.queue, { root: s.root, paths: ['b/README.md'] });
  expect(lines).toEqual([{ root: s.root, paths: ['a/README.md'] }]);
  expect(await s.job.step(go)).toBe(true);
  expect(s.map.areas('repo')).toEqual(['a']);
  expect(await s.job.step(go)).toBe(false);
  expect(s.map.areas('repo').sort()).toEqual(['a', 'b']);
});

test('should stop between worktrees when he comes back and finish the rest next time', async () => {
  const s = setup({ 'a/README.md': '# A\n\nOne.' });
  enqueue(s.queue, { root: s.root, paths: ['a/README.md'] });
  enqueue(s.queue, { root: '/elsewhere', full: true });
  let calls = 0;
  expect(await s.job.step({ stopped: () => calls++ > 0 })).toBe(true);
  expect(readFileSync(`${s.queue}.draining`, 'utf8')).toContain('/elsewhere');
  expect(await s.job.step(go)).toBe(false);
  expect(existsSync(`${s.queue}.draining`)).toBe(false);
});

test('should finish a drain left by a crashed run before taking the queue', async () => {
  const s = setup({ 'a/README.md': '# A\n\nOne.' });
  writeFileSync(`${s.queue}.draining`, JSON.stringify({ root: s.root, paths: ['a/README.md'] }) + '\n{broken\n');
  enqueue(s.queue, { root: s.root, paths: [] });
  expect(await s.job.step(go)).toBe(true);
  expect(s.map.areas('repo')).toEqual(['a']);
});

test('should diff a commit range, and refresh the whole worktree when git cannot', async () => {
  const diffed: string[][] = [];
  const s = setup({ 'a/README.md': '# A\n\nOne.', 'b/README.md': '# B\n\nTwo.' }, {
    diff: (_r, from, to) => (diffed.push([from, to]), from === 'bad' ? null : ['a/README.md']),
  });
  enqueue(s.queue, { root: s.root, from: 'h1', to: 'h2' });
  enqueue(s.queue, { root: s.root, from: 'h2', to: 'h2' });
  await s.job.step(go);
  expect(diffed).toEqual([['h1', 'h2']]);
  expect(s.map.areas('repo')).toEqual(['a']);
  enqueue(s.queue, { root: s.root, from: 'bad', to: 'h3' });
  await s.job.step(go);
  expect(s.map.areas('repo').sort()).toEqual(['a', 'b']);
});

test('should skip a worktree that is not in a git repo', async () => {
  const s = setup({});
  enqueue(s.queue, { root: '/not/a/repo', full: true });
  expect(await s.job.step(go)).toBe(false);
});

test('should let other work run while git lists a worktree for a full refresh', async () => {
  const base = mkdtempSync(join(tmpdir(), 'kit-queue-'));
  const root = join(base, 'wt');
  mkdirSync(join(root, 'a'), { recursive: true });
  writeFileSync(join(root, 'a/README.md'), '# A\n\nOne.');
  const map = openMap(join(base, 'map.db'));
  let release: (files: string[]) => void = () => {};
  const job = refreshJob({ store: map, queue: join(base, 'queue'), repoOf: () => ({ key: 'repo', root, owner: 'acme' }),
    git: { files: () => new Promise<string[]>((r) => (release = r)), diff: () => null } });
  enqueue(join(base, 'queue'), { root, full: true });
  const done = job.step(go);
  let ran = false;
  setTimeout(() => (ran = true), 0);
  await Bun.sleep(5);
  expect([ran, map.areas('repo')]).toEqual([true, []]);
  release(['a/README.md']);
  expect(await done).toBe(false);
  expect(map.areas('repo')).toEqual(['a']);
});

test('should list and diff a real repo the same way with or without holding the thread', async () => {
  const root = mkdtempSync(join(tmpdir(), 'kit-git-'));
  const sh = (...a: string[]) => Bun.spawnSync(['git', '-C', root, ...a], { stdout: 'pipe', stderr: 'ignore' }).stdout.toString().trim();
  sh('init', '-q');
  mkdirSync(join(root, 'a'));
  writeFileSync(join(root, 'a/x.ts'), '1');
  sh('add', '.');
  sh('-c', 'user.name=t', '-c', 'user.email=t@t', 'commit', '-qm', 'one');
  const h1 = sh('rev-parse', 'HEAD');
  writeFileSync(join(root, 'b.ts'), '2');
  sh('add', '.');
  sh('-c', 'user.name=t', '-c', 'user.email=t@t', 'commit', '-qm', 'two');
  const h2 = sh('rev-parse', 'HEAD');
  expect(await gitAsync.files(root)).toEqual(['a/x.ts', 'b.ts']);
  expect(await gitAsync.files(root)).toEqual(git.files(root));
  expect(await gitAsync.diff(root, h1, h2)).toEqual(['b.ts']);
  expect(await gitAsync.diff(root, 'nope', h2)).toBeNull();
  expect(await gitAsync.files(join(tmpdir(), 'kit-no-repo-here'))).toBeNull();
});
