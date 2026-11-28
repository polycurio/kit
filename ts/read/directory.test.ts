import { afterEach, expect, test } from 'bun:test';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createDirectory, transcriptPath } from './directory';

let home = '';
afterEach(() => home && rmSync(home, { recursive: true, force: true }));

const NOW = Date.parse('2026-11-27T12:00:00.000Z');
const agents = (list: object[]) => JSON.stringify(list);
const devs = {
  stacks: { 'feat-copilot-assistant-ui': { session_pid: 101, purpose: { title: 'Copilot assistant UI' } }, other: { session_pid: 999, purpose: { title: 'x' } } },
  ui: { selected_stack: 'feat-copilot-assistant-ui', shared: { worktree: '/w/wt-ui-copilot-aui', public_port: 3000 } },
};

function setup(chats: object[] | ((home: string) => object[]), over: Partial<Parameters<typeof createDirectory>[0]> = {}) {
  home = mkdtempSync(join(tmpdir(), 'metis-dir-'));
  const list = typeof chats === 'function' ? chats(home) : chats;
  const calls: string[][] = [];
  const exec = async (cmd: string[]) => {
    calls.push(cmd);
    if (cmd[0] === 'claude') return agents(list);
    if (cmd[0] === 'devs') return JSON.stringify(devs);
    if (cmd[0] === 'git') return cmd[2] === '/w/wt-ui-copilot-aui/ui' ? '/w/wt-ui-copilot-aui\n' : `${cmd[2]}\n`;
    throw new Error(`unexpected ${cmd.join(' ')}`);
  };
  const dir = createDirectory({ exec, home, now: () => NOW, ...over });
  return { dir, calls };
}

const chat = (o: object) => ({ pid: 101, cwd: '/w/wt-ui-copilot-aui/ui', kind: 'interactive', sessionId: 's1', name: 'copilot-docs', status: 'idle', ...o });

test('should map cwd to the projects folder name the way Claude Code does', () => {
  expect(transcriptPath('/Users/h/work/repo', 'abc', '/Users/h')).toBe(
    '/Users/h/.claude/projects/-Users-h-work-repo/abc.jsonl',
  );
  expect(transcriptPath('/private/tmp/claude-501/x.y', 'abc', '/h')).toBe('/h/.claude/projects/-private-tmp-claude-501-x-y/abc.jsonl');
});

test('should exclude chats whose cwd is under the metis run dir', async () => {
  const { dir } = setup([chat({}), chat({ sessionId: 's2', pid: 102, cwd: '/m/.metis/run/chat' })], { skip: (cwd) => cwd.startsWith('/m/.metis/run') });
  expect((await dir.list()).map((c) => c.sessionId)).toEqual(['s1']);
});

test('should link a chat to its devs stack when stacks[s].session_pid equals its pid and mark served when that stack is ui.selected_stack', async () => {
  const { dir } = setup([chat({}), chat({ sessionId: 's2', pid: 202, cwd: '/w/other', name: 'other' })]);
  const [a, b] = await dir.list();
  expect(a).toMatchObject({ stack: 'feat-copilot-assistant-ui', purpose: 'Copilot assistant UI', served: true, worktree: '/w/wt-ui-copilot-aui' });
  expect(b).toMatchObject({ stack: null, served: false, worktree: '/w/other' });
});

test('should normalise background kind and keep waiting and working statuses', async () => {
  const { dir } = setup([chat({ kind: 'background', status: 'working' }), chat({ sessionId: 's2', pid: 3, status: 'waiting' })]);
  expect((await dir.list()).map((c) => [c.kind, c.status])).toEqual([['bg', 'working'], ['interactive', 'waiting']]);
});

test('should list files touched in the last 6 hours and the last prompt from the transcript tail', async () => {
  const { dir } = setup([chat({})]);
  const t = transcriptPath('/w/wt-ui-copilot-aui/ui', 's1', home);
  mkdirSync(join(t, '..'), { recursive: true });
  const asst = (ts: string, file: string) =>
    JSON.stringify({ type: 'assistant', timestamp: ts, message: { content: [{ type: 'tool_use', name: 'Edit', input: { file_path: file } }] } });
  writeFileSync(t, [
    asst('2026-11-27T02:00:00.000Z', '/w/old.tsx'),
    asst('2026-11-27T11:00:00.000Z', '/w/ui/EmptyState.tsx'),
    JSON.stringify({ type: 'user', timestamp: '2026-11-27T11:30:00.000Z', message: { content: 'make the empty state friendlier' } }),
  ].join('\n') + '\n');
  const [c] = await dir.list();
  expect(c!.recentFiles).toEqual(['/w/ui/EmptyState.tsx']);
  expect(c!.lastPrompt).toBe('make the empty state friendlier');
  expect(c!.transcript).toBe(t);
});

test('should cache the list for 2 seconds', async () => {
  let now = NOW;
  const { dir, calls } = setup([chat({})], { now: () => now });
  await dir.list();
  await dir.list();
  expect(calls.filter((c) => c[0] === 'claude')).toHaveLength(1);
  now += 2001;
  await dir.list();
  expect(calls.filter((c) => c[0] === 'claude')).toHaveLength(2);
});

test('should still list chats when devs is unavailable', async () => {
  const { dir } = setup([chat({})], {
    exec: async (cmd) => {
      if (cmd[0] === 'claude') return agents([chat({})]);
      if (cmd[0] === 'git') return '/w/wt-ui-copilot-aui\n';
      throw new Error('devs: not configured');
    },
  });
  expect(await dir.list()).toMatchObject([{ sessionId: 's1', stack: null, served: false }]);
});

test('should leave automated sessions out of the chat directory', async () => {
  const { dir } = setup((h) => [chat({}), chat({ sessionId: 'obs', pid: 103, cwd: join(h, '.claude-mem/observer-sessions') }), chat({ sessionId: 'tmp', pid: 104, cwd: '/private/tmp/claude-501/x' })]);
  const list = await dir.list();
  expect(list.map((c: { sessionId: string }) => c.sessionId)).toEqual(['s1']);
});

test('should keep the shell status when claude agents reports it', async () => {
  const { dir } = setup([chat({ status: 'shell' })]);
  expect((await dir.list()).map((c) => c.status)).toEqual(['shell']);
});

test('should include automated chats flagged when includeAutomated is true', async () => {
  const { dir } = setup((h) => [chat({ startedAt: 1234 }), chat({ sessionId: 'obs', pid: 103, cwd: join(h, '.claude-mem/observer-sessions') })], { includeAutomated: true });
  const list = await dir.list();
  expect(list.map((c) => [c.sessionId, c.automated, c.startedAt])).toEqual([['s1', false, 1234], ['obs', true, 0]]);
});

test('should not ask devs when devs is false', async () => {
  const { dir, calls } = setup([chat({})], { devs: false });
  expect(await dir.list()).toMatchObject([{ sessionId: 's1', stack: null, served: false }]);
  expect(calls.some((c) => c[0] === 'devs')).toBe(false);
});

test('should give the newest assistant or user entry time as lastActivityAt when the transcript has them', async () => {
  const { dir } = setup([chat({})]);
  const t = transcriptPath('/w/wt-ui-copilot-aui/ui', 's1', home);
  mkdirSync(join(t, '..'), { recursive: true });
  writeFileSync(t, [
    JSON.stringify({ type: 'user', timestamp: '2026-11-27T11:00:00.000Z', message: { content: 'go' } }),
    JSON.stringify({ type: 'assistant', timestamp: '2026-11-27T11:05:00.000Z', message: { content: [] } }),
    JSON.stringify({ type: 'system', subtype: 'turn_duration', timestamp: '2026-11-27T11:09:00.000Z' }),
  ].join('\n') + '\n');
  expect((await dir.list())[0]!.lastActivityAt).toBe(Date.parse('2026-11-27T11:05:00.000Z'));
});

test('should give lastActivityAt null when the chat has no transcript yet', async () => {
  const { dir } = setup([chat({})]);
  expect((await dir.list())[0]!.lastActivityAt).toBeNull();
});

test('should cut the last prompt at 200 characters without splitting an emoji', async () => {
  const { dir } = setup([chat({})]);
  const t = transcriptPath('/w/wt-ui-copilot-aui/ui', 's1', home);
  mkdirSync(join(t, '..'), { recursive: true });
  writeFileSync(t, JSON.stringify({ type: 'user', timestamp: '2026-11-27T11:00:00.000Z', message: { content: 'p'.repeat(199) + '😀 more' } }) + '\n');
  const p = (await dir.list())[0]!.lastPrompt!;
  expect([...p].length).toBe(200);
  expect(p.isWellFormed()).toBe(true);
});

test('should read a chat afresh when it is listed again after it was gone', async () => {
  let now = NOW;
  let list = [chat({})];
  const { dir } = setup([], {
    now: () => now,
    exec: async (cmd) => {
      if (cmd[0] === 'claude') return agents(list);
      if (cmd[0] === 'git') return '/w/wt-ui-copilot-aui\n';
      throw new Error('no devs');
    },
  });
  const t = transcriptPath('/w/wt-ui-copilot-aui/ui', 's1', home);
  mkdirSync(join(t, '..'), { recursive: true });
  const prompt = (text: string) => JSON.stringify({ type: 'user', timestamp: '2026-11-27T11:00:00.000Z', message: { content: text } }) + '\n';
  writeFileSync(t, prompt('a first prompt that is quite long'));
  expect((await dir.list())[0]!.lastPrompt).toBe('a first prompt that is quite long');
  list = [];
  now += 3000;
  expect(await dir.list()).toEqual([]);
  writeFileSync(t, prompt('short'));
  list = [chat({})];
  now += 3000;
  expect((await dir.list())[0]!.lastPrompt).toBe('short');
});
