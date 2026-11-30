// Collision lines in the search footer (metis docs/designs/code-map.md T8): another live chat edited a matched file
// in the last 2 hours.
import { expect, test } from 'bun:test';
import { mkdirSync, mkdtempSync, realpathSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { createFooter, type HookInput, type Other } from './footer';
import type { RepoOf } from './repo';
import { openMap } from './store';

const H = 3600_000;

function world(others: Other[]) {
  const base = realpathSync(mkdtempSync(join(tmpdir(), 'kit-collide-')));
  const root = join(base, 'repo');
  const wt = join(base, 'repo-wt-b');
  for (const r of [root, wt])
    for (const f of ['apps/bar/a.swift', 'apps/bar/b.swift', 'src/z.ts']) {
      mkdirSync(dirname(join(r, f)), { recursive: true });
      writeFileSync(join(r, f), '');
    }
  const map = openMap(join(base, 'map.db'));
  map.put('R', new Map([['apps/bar', { text: 'The Swift menu bar.', source: 'readme', ref: 'apps/bar/README.md' }]]));
  // Both worktrees are one repo: the same key.
  const repoOf: RepoOf = (f) => (f.startsWith(root + '/') ? { key: 'R', root, owner: 'a' } : f.startsWith(wt + '/') ? { key: 'R', root: wt, owner: 'a' } : null);
  let t = 10 * H;
  const list = { others };
  const footer = createFooter({ store: map, home: '/h', repoOf, now: () => t, automated: (cwd) => cwd.startsWith('/auto'), others: () => list.others });
  return { root, wt, footer, list, later: (ms: number) => (t += ms), at: (ago: number) => t - ago };
}

const other = (o: Partial<Other>): Other => ({ sessionId: 'b', name: 'metis-fc', cwd: '/w/b', worktree: null, purpose: null, edits: [], ...o });
const grep = (root: string, stdout: string, extra: Partial<HookInput> = {}): HookInput =>
  ({ session_id: 'a', cwd: root, tool_name: 'Bash', tool_input: { command: 'grep -rn x .' }, tool_response: { stdout, stderr: '' }, ...extra });
const context = (out: string) => (out ? (JSON.parse(out).hookSpecificOutput.additionalContext as string) : '');

test('should name the other chat and its worktree when it edited a matched file in another worktree of the repo', () => {
  const w = world([]);
  w.list.others = [other({ worktree: w.wt, purpose: 'bar polish', edits: [{ path: join(w.wt, 'apps/bar/a.swift'), at: w.at(12 * 60_000) }] })];
  expect(context(w.footer(grep(w.root, 'apps/bar/a.swift:1:x'))).split('\n')).toEqual([
    'Other live chats edited matched files in the last 2 hours:',
    '- apps/bar/a.swift was edited 12 min ago by the metis-fc chat in repo-wt-b (bar polish)',
    'Code map, what the matched folders are for:',
    '- apps/bar: The Swift menu bar. (apps/bar/README.md)',
  ]);
});

test("should never count the searching chat's own edits, edits over 2 hours old, or automated chats", () => {
  const w = world([]);
  const file = (r: string) => join(r, 'apps/bar/a.swift');
  w.list.others = [
    other({ sessionId: 'a', name: 'me', edits: [{ path: file(w.wt), at: w.at(60_000) }] }),
    other({ sessionId: 'old', edits: [{ path: file(w.wt), at: w.at(2 * H + 1) }] }),
    other({ sessionId: 'mem', cwd: '/auto/observer', edits: [{ path: file(w.wt), at: w.at(60_000) }] }),
  ];
  expect(context(w.footer(grep(w.root, 'apps/bar/a.swift:1:x')))).not.toContain('edited');
});

test('should say a collision again only after that chat edits the file again', () => {
  const w = world([]);
  const path = join(w.wt, 'apps/bar/b.swift');
  w.list.others = [other({ edits: [{ path, at: w.at(5 * 60_000) }] })];
  const q = grep(w.root, 'apps/bar/b.swift:1:x');
  expect(context(w.footer(q))).toContain('apps/bar/b.swift was edited 5 min ago');
  expect(w.footer(q)).toBe('');
  w.later(10 * 60_000);
  expect(w.footer(q)).toBe('');
  w.list.others = [other({ edits: [{ path, at: w.at(60_000) }] })];
  expect(context(w.footer(q)).split('\n')).toEqual(['Other live chats edited matched files in the last 2 hours:', '- apps/bar/b.swift was edited 1 min ago by the metis-fc chat']);
});

test('should list at most 3 collisions, newest first, and none for matched folders', () => {
  const w = world([]);
  const files = ['apps/bar/a.swift', 'apps/bar/b.swift', 'src/z.ts'];
  w.list.others = [
    other({ sessionId: 'b', edits: files.map((f, i) => ({ path: join(w.wt, f), at: w.at((i + 1) * 60_000) })) }),
    other({ sessionId: 'c', name: 'metis-ca', edits: [{ path: join(w.wt, 'src/z.ts'), at: w.at(30 * 60_000) }] }),
  ];
  const lines = context(w.footer(grep(w.root, files.map((f) => `${f}:1:x`).join('\n')))).split('\n').filter((l) => l.includes(' was edited '));
  expect(lines).toEqual([
    '- apps/bar/a.swift was edited 1 min ago by the metis-fc chat',
    '- apps/bar/b.swift was edited 2 min ago by the metis-fc chat',
    '- src/z.ts was edited 3 min ago by the metis-fc chat',
  ]);
  const dir = { ...grep(w.root, ''), tool_name: 'Glob', tool_input: { pattern: '*' }, tool_response: { filenames: [join(w.root, 'apps/bar')] } };
  expect(context(w.footer({ ...dir, session_id: 'z' }))).not.toContain('edited');
});

test('should give the usual footer when the chat list is not there yet or fails', () => {
  const w = world([]);
  (w.list as { others: Other[] | null }).others = null;
  expect(context(w.footer(grep(w.root, 'apps/bar/a.swift:1:x')))).toBe('Code map, what the matched folders are for:\n- apps/bar: The Swift menu bar. (apps/bar/README.md)');
  const broken = createFooter({ store: openMap(':memory:'), home: '/h', repoOf: () => null, others: () => { throw new Error('down'); } });
  expect(broken(grep(w.root, 'apps/bar/a.swift:1:x'))).toBe('');
});

test('should name the worktree the edit was made in when the chat started in another one', () => {
  const w = world([]);
  w.list.others = [other({ worktree: w.root, purpose: 'main checkout', edits: [{ path: join(w.wt, 'src/z.ts'), at: w.at(60_000) }] })];
  expect(context(w.footer(grep(w.root, 'src/z.ts:1:x')))).toContain('- src/z.ts was edited 1 min ago by the metis-fc chat in repo-wt-b\n');
});
