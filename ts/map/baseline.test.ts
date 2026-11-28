import { expect, test } from 'bun:test';
import { mkdirSync, mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { baseline, collisions, gitRepoOf, measure, readLines, summarise, type RepoOf, type SessionStats } from './baseline';

const repoOf: RepoOf = (f) => (f.startsWith('/w/a/') ? { key: '/w/a/.git', root: '/w/a', owner: 'acme' } : f.startsWith('/w/b/') ? { key: '/w/a/.git', root: '/w/b', owner: 'acme' } : null);
const at = (min: number) => new Date(Date.UTC(2026, 10, 29, 10, min)).toISOString();
const use = (id: string, name: string, input: object, min = 0) =>
  JSON.stringify({ type: 'assistant', timestamp: at(min), cwd: '/w/a', message: { content: [{ type: 'tool_use', id, name, input }] } });
const result = (id: string, content: unknown, extra: object = {}) =>
  JSON.stringify({ type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: id, content }] }, ...extra });

test('should count Grep, Glob and Bash grep|rg|find as searches and estimate their tokens at 4 characters each', () => {
  const s = measure('s1', [
    use('1', 'Grep', { pattern: 'x' }), result('1', 'a'.repeat(40)),
    use('2', 'Glob', { pattern: '*' }), result('2', [{ type: 'text', text: 'b'.repeat(8) }]),
    use('3', 'Bash', { command: 'cd src && rg foo' }), result('3', 'c'.repeat(4)),
    use('4', 'Bash', { command: 'bun test' }), result('4', 'd'.repeat(400)),
  ], repoOf);
  expect(s).toMatchObject({ searches: 3, searchTokens: 10 + 2 + 1, reads: 0 });
});

test('should count Read tokens and Explore totals separately from searches', () => {
  const s = measure('s1', [
    use('1', 'Read', { file_path: '/w/a/x.ts' }), result('1', 'e'.repeat(20)),
    use('2', 'Agent', { subagent_type: 'Explore' }), result('2', 'done', { toolUseResult: { agentType: 'Explore', totalTokens: 5000 } }),
  ], repoOf);
  expect(s).toMatchObject({ reads: 1, readTokens: 5, explores: 1, exploreTokens: 5000, searches: 0 });
});

test('should record edits by repo-relative path and take the realm from the repo owner', () => {
  const s = measure('s1', [use('1', 'Edit', { file_path: '/w/a/src/x.ts' }, 5), use('2', 'Read', { file_path: '/w/a/src/y.ts' }), use('3', 'Write', { file_path: '/elsewhere/z' })], repoOf);
  expect(s.edits).toEqual([{ repo: '/w/a/.git', path: 'src/x.ts', at: Date.parse(at(5)) }]);
  expect(s.realm).toBe('acme');
});

test('should skip lines that are not JSON without failing', () => {
  expect(measure('s1', ['{not json', '', use('1', 'Grep', {})], repoOf).searches).toBe(1);
});

const stats = (session: string, edits: SessionStats['edits'], realm = 'acme'): SessionStats => ({
  session, cwd: '/w/a', realm, searches: 0, searchTokens: 0, reads: 0, readTokens: 0, explores: 0, exploreTokens: 0, edits,
});

test('should count a collision when two chats edit the same repo file in two worktrees within two hours', () => {
  const e = (min: number) => ({ repo: '/w/a/.git', path: 'src/x.ts', at: Date.parse(at(0)) + min * 60_000 });
  expect(collisions([stats('a', [e(0)]), stats('b', [e(30)])])).toBe(1);
  expect(collisions([stats('a', [e(0)]), stats('b', [e(121)])])).toBe(0);
  expect(collisions([stats('a', [e(0), e(10)])])).toBe(0);
  expect(collisions([stats('a', [e(0), e(5)]), stats('b', [e(1), e(6)])])).toBe(1);
});

test('should average per session within each realm, largest realm first', () => {
  const a = { ...stats('a', []), searchTokens: 100 };
  const b = { ...stats('b', []), searchTokens: 300 };
  const c = { ...stats('c', [], 'other'), searchTokens: 7 };
  expect(summarise([c, a, b]).map((r) => [r.realm, r.sessions, r.perSession.searchTokens])).toEqual([['acme', 2, 200], ['other', 1, 7]]);
});

test('should resolve a linked worktree to its main repo common dir and read the GitHub owner', () => {
  const root = mkdtempSync(join(tmpdir(), 'kit-map-'));
  mkdirSync(join(root, 'main/.git/worktrees/wt'), { recursive: true });
  writeFileSync(join(root, 'main/.git/config'), '[remote "origin"]\n\turl = git@github.com:acme/main.git\n');
  writeFileSync(join(root, 'main/.git/worktrees/wt/commondir'), '../..\n');
  mkdirSync(join(root, 'wt/src'), { recursive: true });
  writeFileSync(join(root, 'wt/.git'), `gitdir: ${join(root, 'main/.git/worktrees/wt')}\n`);
  const r = gitRepoOf();
  expect(r(join(root, 'wt/src/x.ts'))).toEqual({ key: join(root, 'main/.git'), root: join(root, 'wt'), owner: 'acme' });
  expect(r(join(root, 'main/y.ts'))?.key).toBe(join(root, 'main/.git'));
  expect(r('/no/repo/here.ts')).toBeNull();
});

test('should leave automated sessions out of the baseline', () => {
  const home = mkdtempSync(join(tmpdir(), 'kit-home-'));
  const dir = join(home, 'projects');
  mkdirSync(join(dir, 'p'), { recursive: true });
  const line = (cwd: string) => JSON.stringify({ type: 'assistant', cwd, message: { content: [{ type: 'tool_use', id: '1', name: 'Grep', input: {} }] } });
  writeFileSync(join(dir, 'p/mine.jsonl'), line('/w/a') + '\n');
  writeFileSync(join(dir, 'p/observer.jsonl'), line(join(home, '.claude-mem/obs')) + '\n');
  expect(baseline(dir, home, repoOf).sessions).toBe(1);
});

test('should read lines across chunk boundaries without breaking a multi-byte character', () => {
  const dir = mkdtempSync(join(tmpdir(), 'kit-lines-'));
  writeFileSync(join(dir, 'f'), 'aé\nüb\n\nlast');
  expect([...readLines(join(dir, 'f'), 3)]).toEqual(['aé', 'üb', '', 'last']);
});

test('should take the realm from the repos a chat touched when its working folder is not a repo', () => {
  const line = (id: string, name: string, input: object) => JSON.stringify({ type: 'assistant', cwd: '/w', message: { content: [{ type: 'tool_use', id, name, input }] } });
  const s = measure('s1', [line('1', 'Read', { file_path: '/w/a/x.ts' }), line('2', 'Grep', { path: '/w/b/src' })], repoOf);
  expect(s.realm).toBe('acme');
});

test('should skip a line longer than the limit and keep the lines around it', () => {
  const dir = mkdtempSync(join(tmpdir(), 'kit-long-'));
  writeFileSync(join(dir, 'f'), 'a\n' + 'x'.repeat(50) + '\nb\n' + 'y'.repeat(50));
  expect([...readLines(join(dir, 'f'), 8, 16)]).toEqual(['a', 'b']);
});
