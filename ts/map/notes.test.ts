import { expect, test } from 'bun:test';
import { mkdirSync, mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { areaAt } from './notes';
import type { RepoOf } from './repo';

function repo() {
  const base = mkdtempSync(join(tmpdir(), 'kit-notes-'));
  const root = join(base, 'metis');
  mkdirSync(join(root, 'packages/core/src'), { recursive: true });
  writeFileSync(join(root, 'packages/core/src/main.ts'), '');
  const repoOf: RepoOf = (f) => (f.startsWith(root + '/') ? { key: join(root, '.git'), root, owner: 'acme' } : null);
  return { base, root, repoOf };
}

test('should take a folder as its own area and a file as its folder', () => {
  const r = repo();
  expect(areaAt('packages/core', r.root, r.repoOf)).toEqual({ repo: join(r.root, '.git'), root: r.root, area: 'packages/core', name: 'metis' });
  expect(areaAt(join(r.root, 'packages/core/src/main.ts'), '/anywhere', r.repoOf)).toMatchObject({ area: 'packages/core/src' });
});

test('should refuse the repo root, a missing path and a path outside any repo', () => {
  const r = repo();
  expect(areaAt('.', r.root, r.repoOf)).toEqual({ error: expect.stringContaining('repo root is never an area') });
  expect(areaAt('nope', r.root, r.repoOf)).toEqual({ error: 'nope does not exist' });
  expect(areaAt(r.base, '/', r.repoOf)).toEqual({ error: `${r.base} is not in a git repo` });
});
