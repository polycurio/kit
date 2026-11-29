import { expect, test } from 'bun:test';
import { mkdirSync, mkdtempSync, realpathSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { bashSearch, createFooter, matchedPaths, tokens, type HookInput } from './footer';
import type { RepoOf } from './repo';
import { openMap } from './store';

function world() {
  const base = realpathSync(mkdtempSync(join(tmpdir(), 'kit-footer-')));
  const root = join(base, 'repo');
  for (const f of ['apps/bar/a.swift', 'apps/bar/b.swift', 'packages/core/src/main.ts', 'packages/core/src/x.ts', 'lib/old/y.ts', 'src/z.ts', 'top.ts']) {
    mkdirSync(dirname(join(root, f)), { recursive: true });
    writeFileSync(join(root, f), '');
  }
  const map = openMap(join(base, 'map.db'));
  map.put('R', new Map([
    ['apps/bar', { text: 'The Swift menu bar.', source: 'readme', ref: 'apps/bar/README.md' }],
    ['packages/core', { text: 'metis-core in Bun/TypeScript', source: 'adr', ref: 'docs/decisions/0004-core.md' }],
  ]));
  map.note('R', 'lib/old', 'Kept for the v1 export.');
  const repoOf: RepoOf = (f) => (f.startsWith(root + '/') ? { key: 'R', root, owner: 'acme' } : null);
  let t = 0;
  const home = join(base, 'home');
  const footer = createFooter({ store: map, home, repoOf, now: () => t, automated: (cwd) => cwd.startsWith(join(home, '.claude-mem')) }); // the temp folder is itself automated
  return { base, root, map, footer, later: (ms: number) => (t += ms) };
}

const bash = (root: string, command: string, stdout: string, extra: Partial<HookInput> = {}): HookInput =>
  ({ session_id: 's1', cwd: root, tool_name: 'Bash', tool_input: { command }, tool_response: { stdout, stderr: '' }, ...extra });
const context = (out: string) => (out ? JSON.parse(out).hookSpecificOutput.additionalContext as string : '');

test('should split a command into words and operators, keeping quoted text whole', () => {
  expect(tokens(`grep -rn "a|b" 'c d' src 2>/dev/null | head -5`)).toEqual(['grep', '-rn', 'a|b', 'c d', 'src', '2>', '/dev/null', '|', 'head', '-5']);
  expect(tokens('grep "open')).toBeNull();
});

test('should read grep, rg and find with a cd first and filters after, and nothing else', () => {
  expect(bashSearch('cd src && rg foo | head', '/w', '/h')).toEqual({ tool: 'rg', args: ['foo'], cwd: '/w/src' });
  expect(bashSearch('grep -rn x . | grep -v test | cut -d: -f1 | sort | uniq', '/w', '/h')?.tool).toBe('grep');
  expect(bashSearch('cd ~/work && find . -name "*.ts"', '/w', '/h')?.cwd).toBe('/h/work');
  expect(bashSearch('grep x a; sed -n 1p b', '/w', '/h')).toBeNull();
  expect(bashSearch('grep x a | xargs rm', '/w', '/h')).toBeNull();
  expect(bashSearch('grep x a && echo done', '/w', '/h')).toBeNull();
  expect(bashSearch('bun test', '/w', '/h')).toBeNull();
});

test('should take paths from grep lines, context lines and find output, keeping only ones that exist', () => {
  const w = world();
  const out = ['apps/bar/a.swift:3:let x = 1', 'apps/bar/b.swift-4-context', '--', 'const x: 1', 'nothing/here.ts:1:x'].join('\n');
  expect(matchedPaths(bash(w.root, 'grep -rn -C1 x .', out), '/h').sort()).toEqual([join(w.root, 'apps/bar/a.swift'), join(w.root, 'apps/bar/b.swift')]);
  expect(matchedPaths(bash(w.root, 'find packages -name "*.ts"', 'packages/core/src/x.ts\npackages/core/src\n'), '/h')).toEqual([join(w.root, 'packages/core/src/x.ts'), join(w.root, 'packages/core/src')]);
});

test('should take only the searched file when grep reads a single file, and nothing from count or exec forms', () => {
  const w = world();
  expect(matchedPaths(bash(w.root, 'grep -n foo src/z.ts | head', '12:foo\n'), '/h')).toEqual([join(w.root, 'src/z.ts')]);
  expect(matchedPaths(bash(w.root, 'grep -rc foo .', 'src/z.ts:0\n'), '/h')).toEqual([]);
  expect(matchedPaths(bash(w.root, 'find . -name "*.ts" -exec grep -l x {} +', './src/z.ts\n'), '/h')).toEqual([]);
});

test('should read the Grep and Glob tools: filenames, content lines, and a single-file path', () => {
  const w = world();
  const grep = { session_id: 's', cwd: w.root, tool_name: 'Grep' };
  expect(matchedPaths({ ...grep, tool_input: { pattern: 'x' }, tool_response: { mode: 'files_with_matches', filenames: [join(w.root, 'src/z.ts')] } }, '/h')).toEqual([join(w.root, 'src/z.ts')]);
  expect(matchedPaths({ ...grep, tool_input: { pattern: 'x', path: 'apps' }, tool_response: { mode: 'content', content: 'bar/a.swift:1:x' } }, '/h')).toEqual([join(w.root, 'apps/bar/a.swift')]);
  expect(matchedPaths({ ...grep, tool_input: { pattern: 'x', path: 'top.ts' }, tool_response: { content: '1:x' } }, '/h')).toEqual([join(w.root, 'top.ts')]);
  expect(matchedPaths({ ...grep, tool_name: 'Glob', tool_input: { pattern: '**/*.swift' }, tool_response: { filenames: [join(w.root, 'apps/bar/a.swift')] } }, '/h')).toEqual([join(w.root, 'apps/bar/a.swift')]);
  expect(matchedPaths({ ...grep, tool_name: 'Read', tool_input: { file_path: join(w.root, 'top.ts') } }, '/h')).toEqual([]);
});

test('should say what each matched area is for, with where it was learnt, most matches first', () => {
  const w = world();
  const text = context(w.footer(bash(w.root, 'grep -rn x .', 'packages/core/src/x.ts:1:x\napps/bar/a.swift:1:x\napps/bar/b.swift:2:x\nlib/old/y.ts:1:x')));
  expect(text.split('\n')).toEqual([
    'Code map, what the matched folders are for:',
    '- apps/bar: The Swift menu bar. (apps/bar/README.md)',
    '- packages/core: metis-core in Bun/TypeScript (docs/decisions/0004-core.md)',
    '- lib/old: Kept for the v1 export. (his note)',
  ]);
});

test('should say an area once per chat and subagent, and again after a day', () => {
  const w = world();
  const q = bash(w.root, 'grep -n x apps/bar/a.swift', '1:x');
  expect(context(w.footer(q))).toContain('apps/bar');
  expect(w.footer(q)).toBe('');
  expect(context(w.footer({ ...q, agent_id: 'sub1' }))).toContain('apps/bar');
  expect(context(w.footer({ ...q, session_id: 's2' }))).toContain('apps/bar');
  w.later(86_400_001);
  expect(context(w.footer(q))).toContain('apps/bar');
});

test('should hint once per chat to suggest a note for areas nothing is known about', () => {
  const w = world();
  expect(context(w.footer(bash(w.root, 'grep -n x src/z.ts', '1:x')))).toContain('nothing known yet about src. If you work out what one is for, suggest a one-line note');
  expect(w.footer(bash(w.root, 'grep -rn x .', 'src/z.ts:1:x'))).toBe('');
});

test('should treat chats in temp folders as automated by default', () => {
  const w = world();
  const plain = createFooter({ store: w.map, home: '/h', repoOf: () => ({ key: 'R', root: w.root, owner: 'a' }) });
  expect(plain(bash(w.root, 'grep -n x apps/bar/a.swift', '1:x'))).toBe('');
});

test('should give no footer for automated chats, other tools, files outside repos, root files or a missing session', () => {
  const w = world();
  expect(w.footer(bash(join(w.base, 'home', '.claude-mem', 'obs'), `grep -n x ${join(w.root, 'apps/bar/a.swift')}`, '1:x'))).toBe('');
  expect(w.footer(bash(w.root, 'ls apps', 'bar'))).toBe('');
  expect(w.footer(bash(w.root, `grep -n x ${join(w.base, 'map.db')}`, '1:x'))).toBe('');
  expect(w.footer(bash(w.root, 'grep -n x top.ts', '1:x'))).toBe('');
  expect(w.footer({ ...bash(w.root, 'grep -n x src/z.ts', '1:x'), session_id: undefined })).toBe('');
});

test('should give no footer when the map fails or the run goes over its budget', () => {
  const w = world();
  w.map.close();
  expect(w.footer(bash(w.root, 'grep -n x apps/bar/a.swift', '1:x'))).toBe('');
  const slow = createFooter({ store: openMap(join(w.base, 'map2.db')), home: '/h', repoOf: () => ({ key: 'R', root: w.root, owner: 'a' }), budgetMs: -1, automated: () => false });
  expect(slow(bash(w.root, 'grep -n x apps/bar/a.swift', '1:x'))).toBe('');
});

test('should keep the footer to about 150 tokens however many areas match', () => {
  const w = world();
  const long = 'x'.repeat(150);
  const files: string[] = [];
  for (let i = 0; i < 20; i++) {
    const f = `many/a${i}/f.ts`;
    mkdirSync(dirname(join(w.root, f)), { recursive: true });
    writeFileSync(join(w.root, f), '');
    w.map.put('R', new Map([[`many/a${i}`, { text: long, source: 'readme', ref: `many/a${i}/README.md` }]]));
    files.push(`${f}:1:x`);
  }
  expect(context(w.footer(bash(w.root, 'grep -rn x many', files.join('\n')))).length).toBeLessThanOrEqual(600);
});

test('should count every search in an area with nothing known, and word the hint as told', () => {
  const w = world();
  const hinted: string[][] = [];
  const f = createFooter({ store: w.map, home: '/h', repoOf: (p) => (p.startsWith(w.root + '/') ? { key: 'R', root: w.root, owner: 'a' } : null), automated: () => false,
    hint: (u) => (hinted.push(u.map((x) => x.path)), `propose a note for ${u.map((x) => x.label).join(', ')}`) });
  expect(context(f(bash(w.root, 'grep -n x src/z.ts', '1:x')))).toContain('- propose a note for src');
  f(bash(w.root, 'grep -n x src/z.ts', '1:x'));
  f(bash(w.root, 'grep -n x apps/bar/a.swift', '1:x'));
  expect(hinted).toEqual([[join(w.root, 'src')]]);
  expect(w.map.unknown(5)).toEqual([{ repo: 'R', area: 'src', root: w.root, n: 2 }]);
});
