import { expect, test } from 'bun:test';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { docIndex, docLine, refresh, type Git } from './purpose';
import { openMap } from './store';

function worktree(files: Record<string, string>) {
  const root = mkdtempSync(join(tmpdir(), 'kit-purpose-'));
  for (const [f, text] of Object.entries(files)) {
    mkdirSync(dirname(join(root, f)), { recursive: true });
    writeFileSync(join(root, f), text);
  }
  const git: Git = { files: () => Object.keys(files), diff: () => null };
  return { root, git, map: openMap(join(root, 'map.db')) };
}

const adr = (status: string, title: string, body: string) => `---\nstatus: ${status}\ndate: 2026-11-29\n---\n# ${title}\n\n${body}\n`;

test('should read a doc as its first heading and the first sentence of its first paragraph', () => {
  expect(docLine('# metis\n\nA personal helper toolkit. v1 is a review copilot.\n')).toBe('metis: A personal helper toolkit.');
  expect(docLine('---\nname: x\n---\n# Kit\n[![ci](b.svg)](u)\n<p>logo</p>\n\nShared **Swift** for the [apps](a.md).')).toBe('Kit: Shared Swift for the apps.');
  expect(docLine('Just a line\nthat wraps.\n\nSecond.')).toBe('Just a line that wraps.');
  expect(docLine('# Only a heading\n\n```sh\nmake\n```\n')).toBe('Only a heading');
  expect(docLine('\n\n')).toBeNull();
  expect(docLine(`# T\n\n${'word '.repeat(60)}`)!.length).toBe(160);
});

test('should take a directory README over its CLAUDE.md, and CLAUDE.md when there is no README', () => {
  const w = worktree({ 'a/README.md': '# A\n\nFor people.', 'a/CLAUDE.md': '# A rules\n\nFor agents.', 'b/CLAUDE.md': '# B\n\nAgents only.', 'b/x.ts': '' });
  refresh(w.map, 'r', w.root, 'full', { git: w.git });
  expect(w.map.lookup('r', 'a/x')?.purpose).toEqual({ text: 'A: For people.', source: 'readme', ref: 'a/README.md' });
  expect(w.map.lookup('r', 'b/x.ts')?.purpose).toMatchObject({ text: 'B: Agents only.', source: 'claude' });
});

test('should never make the repo root an area and leave directories with no source without a row', () => {
  const w = worktree({ 'README.md': '# Root\n\nThe repo.', 'CLAUDE.md': '# Rules', 'src/x.ts': '', 'src/deep/y.ts': '' });
  refresh(w.map, 'r', w.root, 'full', { git: w.git });
  expect(w.map.areas('r')).toEqual([]);
  expect(w.map.lookup('r', 'src/deep/y.ts')).toEqual({ area: 'src', purpose: null, note: null });
});

test('should name a directory by the newest live ADR whose text names its path exactly', () => {
  const w = worktree({
    'docs/decisions/0001-old.md': adr('accepted', 'Core owns the daemon', 'Code goes in `packages/core/`.'),
    'docs/decisions/0002-new.md': adr('accepted', 'Core is split', 'See packages/core and packages/core/src/x.ts.'),
    'docs/decisions/0003-gone.md': adr('superseded', 'Core is dead', 'packages/core'),
    'docs/decisions/README.md': '# Index\n\npackages/lens',
    'packages/core/src/x.ts': '',
    'packages/lens/y.ts': '',
  });
  const index = docIndex(w.root, { home: w.root });
  expect(index.get('packages/core')).toEqual({ text: 'Core is split', source: 'adr', ref: 'docs/decisions/0002-new.md' });
  expect(index.has('packages/core/src')).toBe(false);
  expect(index.has('packages/lens')).toBe(false);
});

test('should use a global skill for a directory it names by absolute path, never by a relative one', () => {
  const skills = mkdtempSync(join(tmpdir(), 'kit-skills-'));
  const w = worktree({ 'tools/gen/run.ts': '', 'tools/other/x.ts': '', 'docs/decisions/0001-a.md': adr('accepted', 'Decisions live here', 'In docs/decisions.') });
  mkdirSync(join(skills, 'gen'));
  writeFileSync(join(skills, 'gen/SKILL.md'), `---\nname: gen\ndescription: "Builds the generated tables. Use for: regen."\n---\nRuns ${w.root}/tools/gen, then tools/other and ${w.root}/docs/decisions/.\n`);
  const index = docIndex(w.root, { skillDirs: [skills], home: w.root });
  expect(index.get('tools/gen')).toEqual({ text: 'Builds the generated tables.', source: 'skill', ref: join(skills, 'gen/SKILL.md') });
  expect(index.has('tools/other')).toBe(false);
  expect(index.get('docs/decisions')?.source).toBe('adr');
});

test('should let the repo own skills name directories by relative path, but never a hidden or top-level one', () => {
  const w = worktree({
    '.claude/skills/build/SKILL.md': '---\ndescription: Builds the bar app.\n---\nWorks in apps/bar, scripts/ and .github/workflows.\n',
    'apps/bar/x.swift': '',
    'scripts/x.sh': '',
    '.github/workflows/ci.yml': '',
  });
  const index = docIndex(w.root, { home: w.root });
  expect(index.get('apps/bar')).toMatchObject({ text: 'Builds the bar app.', source: 'skill' });
  expect(index.has('.github/workflows')).toBe(false);
  expect(index.has('scripts')).toBe(false);
});

test('should prefer the directory own doc over an ADR that names it', () => {
  const w = worktree({ 'app/README.md': '# App\n\nThe UI.', 'docs/decisions/0001-a.md': adr('accepted', 'App is web', 'app/') });
  refresh(w.map, 'r', w.root, 'full', { git: w.git });
  expect(w.map.lookup('r', 'app/x')?.purpose?.source).toBe('readme');
});

test('should re-derive only the areas holding the changed paths', () => {
  const w = worktree({ 'a/README.md': '# A\n\nOne.', 'b/README.md': '# B\n\nOne.' });
  refresh(w.map, 'r', w.root, 'full', { git: w.git });
  writeFileSync(join(w.root, 'a/README.md'), '# A\n\nTwo.');
  writeFileSync(join(w.root, 'b/README.md'), '# B\n\nTwo.');
  expect(refresh(w.map, 'r', w.root, ['a/README.md'], { git: w.git })).toBe(1);
  expect(w.map.lookup('r', 'a/x')?.purpose?.text).toBe('A: Two.');
  expect(w.map.lookup('r', 'b/x')?.purpose?.text).toBe('B: One.');
});

test('should fall back to an ADR when a README is deleted, and drop the row when nothing names the area', () => {
  const w = worktree({ 'a/README.md': '# A\n\nOne.', 'b/README.md': '# B\n\nOne.', 'docs/decisions/0001-x.md': adr('accepted', 'A is shared', 'a/') });
  refresh(w.map, 'r', w.root, 'full', { git: w.git });
  rmSync(join(w.root, 'a/README.md'));
  rmSync(join(w.root, 'b'), { recursive: true });
  refresh(w.map, 'r', w.root, [join(w.root, 'a/README.md'), 'b/README.md'], { git: w.git });
  expect(w.map.lookup('r', 'a/x')?.purpose).toMatchObject({ text: 'A is shared', source: 'adr' });
  expect(w.map.areas('r')).not.toContain('b');
});

test('should re-derive the areas an ADR named before and names now when it changes', () => {
  const w = worktree({ 'docs/decisions/0001-x.md': adr('accepted', 'Shared code', 'old/'), 'old/x.ts': '', 'new/y.ts': '' });
  refresh(w.map, 'r', w.root, 'full', { git: w.git });
  expect(w.map.lookup('r', 'old/x.ts')?.purpose?.text).toBe('Shared code');
  writeFileSync(join(w.root, 'docs/decisions/0001-x.md'), adr('accepted', 'Shared code', 'new/'));
  refresh(w.map, 'r', w.root, ['docs/decisions/0001-x.md'], { git: w.git });
  expect(w.map.lookup('r', 'old/x.ts')?.purpose).toBeNull();
  expect(w.map.lookup('r', 'new/y.ts')?.purpose?.text).toBe('Shared code');
});

test('should keep notes when a refresh rewrites purposes', () => {
  const w = worktree({ 'a/x.ts': '' });
  w.map.note('r', 'a', 'his note');
  refresh(w.map, 'r', w.root, 'full', { git: w.git });
  expect(w.map.lookup('r', 'a/x.ts')?.note?.text).toBe('his note');
});

test('should use the files the caller listed for a full refresh instead of asking git', () => {
  const w = worktree({ 'a/README.md': '# A\n\nOne.', 'b/README.md': '# B\n\nTwo.' });
  const asked: string[] = [];
  refresh(w.map, 'r', w.root, 'full', { git: { files: (r) => (asked.push(r), []), diff: () => null }, files: ['a/README.md'] });
  expect([asked, w.map.areas('r')]).toEqual([[], ['a']]);
});
