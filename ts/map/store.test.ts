import { expect, test } from 'bun:test';
import { mkdtempSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { Database } from 'bun:sqlite';
import { ancestors, openMap } from './store';

const fresh = () => join(mkdtempSync(join(tmpdir(), 'kit-store-')), 'map.db');
const p = (text: string) => ({ text, source: 'readme' as const, ref: 'x/README.md' });

test('should list the directories a path sits in, nearest first, without the root', () => {
  expect(ancestors('a/b/c.ts')).toEqual(['a/b/c.ts', 'a/b', 'a']);
  expect(ancestors('./a/')).toEqual(['a']);
  expect(ancestors('')).toEqual([]);
});

test('should open the map in WAL mode so reads never wait on a refresh', () => {
  const path = fresh();
  openMap(path).close();
  expect((new Database(path).query('PRAGMA journal_mode').get() as any).journal_mode).toBe('wal');
});

test('should give a file the nearest area above it that has a purpose', () => {
  const m = openMap(fresh());
  m.put('r', new Map([['apps', p('Apps')], ['apps/bar', p('Bar')]]));
  expect(m.lookup('r', 'apps/bar/src/x.swift')).toMatchObject({ area: 'apps/bar', purpose: { text: 'Bar' }, note: null });
  expect(m.lookup('r', 'apps/kit.json')?.area).toBe('apps');
});

test('should prefer a note over a purpose in the same area, but a nearer purpose over a farther note', () => {
  const m = openMap(fresh(), () => 42);
  m.put('r', new Map([['a', p('A')], ['a/b', p('B')]]));
  m.note('r', 'a', 'his words');
  expect(m.lookup('r', 'a/x.ts')).toMatchObject({ area: 'a', purpose: { text: 'A' }, note: { text: 'his words', at: 42 } });
  expect(m.lookup('r', 'a/b/x.ts')).toMatchObject({ area: 'a/b', note: null });
});

test('should make a directory with only a note an area', () => {
  const m = openMap(fresh());
  m.note('r', 'lib/old', 'kept for the v1 export');
  expect(m.lookup('r', 'lib/old/x.ts')).toMatchObject({ area: 'lib/old', purpose: null, note: { text: 'kept for the v1 export' } });
});

test('should answer the top-level directory with nothing known when no area above a file has a source', () => {
  expect(openMap(fresh()).lookup('r', 'src/deep/x.ts')).toEqual({ area: 'src', purpose: null, note: null });
});

test('should give a file at the repo root no area', () => {
  const m = openMap(fresh());
  m.put('r', new Map([['src', p('Src')]]));
  expect(m.lookup('r', 'package.json')).toBeNull();
});

test('should remove an area when a refresh writes null for it, and clear a note with null', () => {
  const m = openMap(fresh());
  m.put('r', new Map([['a', p('A')], ['b', p('B')]]));
  m.note('r', 'b', 'n');
  m.put('r', new Map([['a', null]]));
  m.note('r', 'b', null);
  expect(m.areas('r')).toEqual(['b']);
  expect(m.lookup('r', 'b/x')?.note).toBeNull();
});

test('should keep repos apart and filter areas by source', () => {
  const m = openMap(fresh());
  m.put('r1', new Map([['a', p('A')], ['d', { text: 'D', source: 'adr', ref: 'docs/decisions/0001.md' }]]));
  m.put('r2', new Map([['b', p('B')]]));
  expect(m.lookup('r2', 'a/x')?.purpose).toBeNull();
  expect(m.areas('r1', ['adr', 'skill'])).toEqual(['d']);
});

test('should keep one waiting draft per area, newest wins, until it is dropped', () => {
  const m = openMap(fresh(), () => 7);
  m.draft({ repo: 'r', area: 'a', text: 'first', by: 'session', ref: 'i1' });
  m.draft({ repo: 'r', area: 'a', text: 'second', by: 'metis', ref: 'i2' });
  expect(m.drafts()).toEqual([{ repo: 'r', area: 'a', text: 'second', by: 'metis', ref: 'i2', at: 7 }]);
  expect(m.getDraft('r', 'a')?.ref).toBe('i2');
  m.dropDraft('r', 'a');
  expect(m.drafts()).toEqual([]);
  expect(m.getDraft('r', 'a')).toBeNull();
});

test('should list the most-searched areas that still have no purpose, note or draft', () => {
  const m = openMap(fresh());
  for (let i = 0; i < 3; i++) m.searched('r', 'busy', '/w');
  m.searched('r', 'quiet', '/w');
  for (const a of ['known', 'noted', 'drafted']) for (let i = 0; i < 5; i++) m.searched('r', a, '/w');
  m.put('r', new Map([['known', p('K')]]));
  m.note('r', 'noted', 'n');
  m.draft({ repo: 'r', area: 'drafted', text: 'd', by: 'metis', ref: 'x' });
  expect(m.unknown(10)).toEqual([{ repo: 'r', area: 'busy', root: '/w', n: 3 }, { repo: 'r', area: 'quiet', root: '/w', n: 1 }]);
  expect(m.unknown(1).map((u) => u.area)).toEqual(['busy']);
  m.forget('r', 'busy');
  expect(m.unknown(10).map((u) => u.area)).toEqual(['quiet']);
});
