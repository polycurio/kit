import { afterEach, expect, test } from 'bun:test';
import { appendFileSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createTail, parseLine } from './transcript';

const FX = join(import.meta.dir, '__fixtures__');
const lines = (f: string) => readFileSync(join(FX, f), 'utf8').trim().split('\n');
const all = (f: string) => lines(f).map(parseLine).filter((e) => e !== null);

let dir = '';
afterEach(() => dir && rmSync(dir, { recursive: true, force: true }));
const tmp = () => (dir = mkdtempSync(join(tmpdir(), 'metis-tail-')));

test('should parse enqueue with from-name and dequeue from the worker fixture', () => {
  const es = all('transcript-worker.jsonl');
  const enq = es.find((e) => e.kind === 'enqueue');
  expect(enq).toMatchObject({ kind: 'enqueue', fromName: 'courier-73' });
  expect(enq && 'content' in enq && enq.content).toContain('[metis T-0]');
  expect(es.some((e) => e.kind === 'dequeue')).toBe(true);
});

test('should mark a user entry wrapped in cross-session-message as fromSession', () => {
  const users = all('transcript-worker.jsonl').filter((e) => e.kind === 'user');
  expect(users.map((u) => u.kind === 'user' && u.fromSession)).toEqual([false, true]);
});

test('should treat a typed prompt as not fromSession and skip tool results', () => {
  const users = all('transcript-you.jsonl').filter((e) => e.kind === 'user');
  expect(users).toHaveLength(1);
  expect(users[0]).toMatchObject({ fromSession: false });
});

test('should collect file paths from Edit/Write/Read tool_use inputs on assistant entries', () => {
  const line = JSON.stringify({ type: 'assistant', timestamp: '2026-11-27T12:00:00.000Z', message: { content: [
    { type: 'tool_use', name: 'Edit', input: { file_path: '/w/ui/a.tsx' } },
    { type: 'tool_use', name: 'Read', input: { file_path: '/w/ui/b.tsx' } },
    { type: 'text', text: 'done' },
  ] } });
  expect(parseLine(line)).toMatchObject({ kind: 'assistant', text: 'done', files: ['/w/ui/a.tsx', '/w/ui/b.tsx'] });
});

test('should collect SendMessage calls into sent', () => {
  const line = JSON.stringify({ type: 'assistant', timestamp: '2026-11-27T12:00:00.000Z', message: { content: [
    { type: 'tool_use', name: 'SendMessage', input: { to: 'devs-chat', message: 'is the server up?' } },
  ] } });
  expect(parseLine(line)).toMatchObject({ sent: [{ to: 'devs-chat', text: 'is the server up?' }] });
});

test('should emit turn-end for a turn_duration system entry', () => {
  expect(all('transcript-worker.jsonl').filter((e) => e.kind === 'turn-end')).toHaveLength(2);
});

test('should emit held for a held peer message notice and mode for permission-mode entries', () => {
  const es = all('transcript-held.jsonl');
  expect(es.some((e) => e.kind === 'held')).toBe(true);
  expect(es.find((e) => e.kind === 'mode')).toMatchObject({ mode: 'default' });
});

test('should return null for api-request and other unknown entry types', () => {
  expect(parseLine(JSON.stringify({ type: 'api-request', params: {} }))).toBeNull();
  expect(parseLine('not json')).toBeNull();
});

test('should return only new entries on the second read', async () => {
  const f = join(tmp(), 't.jsonl');
  writeFileSync(f, lines('transcript-worker.jsonl').slice(0, 3).join('\n') + '\n');
  const t = createTail(f);
  expect((await t.read()).length).toBeGreaterThan(0);
  appendFileSync(f, lines('transcript-worker.jsonl')[12] + '\n');
  const next = await t.read();
  expect(next).toHaveLength(1);
  expect(next[0]!.kind).toBe('dequeue');
});

test('should keep a partial last line for the next read when the writer is mid-line', async () => {
  const f = join(tmp(), 't.jsonl');
  const line = lines('transcript-worker.jsonl')[12]!;
  writeFileSync(f, line.slice(0, 20));
  const t = createTail(f);
  expect(await t.read()).toEqual([]);
  appendFileSync(f, line.slice(20) + '\n');
  expect((await t.read()).map((e) => e.kind)).toEqual(['dequeue']);
  expect(t.offset()).toBe(Buffer.byteLength(line + '\n'));
});

test('should start from a given offset and read nothing when the file is missing', async () => {
  const f = join(tmp(), 't.jsonl');
  expect(await createTail(f).read()).toEqual([]);
  const ls = lines('transcript-worker.jsonl');
  writeFileSync(f, ls.join('\n') + '\n');
  const skip = Buffer.byteLength(ls.slice(0, 12).join('\n') + '\n');
  expect((await createTail(f, skip).read())[0]!.kind).toBe('dequeue');
});

test('should list transcripts in project folders and skip stray files', () => {
  const { listTranscripts } = require('./transcript');
  const root = tmp();
  require('node:fs').mkdirSync(join(root, '-w-a'));
  writeFileSync(join(root, '.DS_Store'), '');
  writeFileSync(join(root, '-w-a', 's1.jsonl'), '{}\n');
  writeFileSync(join(root, '-w-a', 'notes.txt'), '');
  expect(listTranscripts(root).map((t: any) => t.path)).toEqual([join(root, '-w-a', 's1.jsonl')]);
  expect(listTranscripts(join(root, 'missing'))).toEqual([]);
});

const asstLine = (extra: object, message: object = {}) =>
  JSON.stringify({ type: 'assistant', timestamp: '2026-11-29T10:00:00.000Z', message: { content: [{ type: 'text', text: 'hi' }], ...message }, ...extra });

test('should read usage, model, message id and request id when an assistant line has them', () => {
  const e = parseLine(
    asstLine(
      { requestId: 'req_1' },
      {
        id: 'msg_1',
        model: 'claude-opus-5-5',
        usage: {
          input_tokens: 2,
          cache_creation_input_tokens: 40182,
          cache_read_input_tokens: 28742,
          output_tokens: 215,
          cache_creation: { ephemeral_1h_input_tokens: 40182, ephemeral_5m_input_tokens: 0 },
        },
      },
    ),
  );
  expect(e).toMatchObject({ kind: 'assistant', model: 'claude-opus-5-5', messageId: 'msg_1', requestId: 'req_1' });
  expect((e as any).usage).toEqual({ input: 2, cacheWrite5m: 0, cacheWrite1h: 40182, cacheRead: 28742, output: 215 });
});

test('should count all cache writes as 5-minute when cache_creation is missing', () => {
  const e = parseLine(asstLine({}, { usage: { input_tokens: 1, cache_creation_input_tokens: 100, cache_read_input_tokens: 0, output_tokens: 3 } }));
  expect((e as any).usage).toEqual({ input: 1, cacheWrite5m: 100, cacheWrite1h: 0, cacheRead: 0, output: 3 });
});

test('should give null usage when an assistant line has none', () => {
  expect(parseLine(asstLine({}))).toMatchObject({ kind: 'assistant', usage: null, model: null, messageId: null, requestId: null });
});

test('should return whole lines only and continue next call when maxBytes cuts mid-line', async () => {
  const p = join(mkdtempSync(join(tmpdir(), 'skopos-tail-')), 't.jsonl');
  const l = (t: string) => JSON.stringify({ type: 'user', message: { content: t } }) + '\n';
  writeFileSync(p, l('one') + l('two') + l('three'));
  const tail = createTail(p);
  const first = await tail.read(l('one').length + 3);
  expect(first.map((e) => (e as any).text)).toEqual(['one']);
  const rest = await tail.read();
  expect(rest.map((e) => (e as any).text)).toEqual(['two', 'three']);
});
