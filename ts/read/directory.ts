// Live list of Claude chats on this Mac, enriched with worktree, devs stack and recent activity. No tokens.
import { existsSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { isAutomated } from './automated';
import { clip } from './text';
import { createTail } from './transcript';
import type { ChatEntry, ChatStatus, Exec } from './types';

const CACHE_MS = 2000;
const RECENT_MS = 6 * 3600_000;
const FIRST_READ_BYTES = 2 * 1024 * 1024;

// Claude Code names a project folder after its cwd with every non-alphanumeric character turned into '-'.
export function transcriptPath(cwd: string, sessionId: string, home: string): string {
  return join(home, '.claude/projects', cwd.replace(/[^a-zA-Z0-9]/g, '-'), `${sessionId}.jsonl`);
}

type Activity = { tail: ReturnType<typeof createTail>; files: Map<string, number>; lastPrompt: string | null; lastAt: number | null };

export function createDirectory(d: {
  exec: Exec;
  home: string;
  skip?: (cwd: string) => boolean;
  isOpenedByMetis?: (sessionId: string) => boolean;
  includeAutomated?: boolean;
  devs?: boolean;
  now?: () => number;
}) {
  const now = d.now ?? Date.now;
  const worktrees = new Map<string, string>();
  const activity = new Map<string, Activity>();
  let cached: { at: number; list: ChatEntry[] } | null = null;

  async function worktreeOf(cwd: string) {
    if (!worktrees.has(cwd)) worktrees.set(cwd, (await d.exec(['git', '-C', cwd, 'rev-parse', '--show-toplevel']).catch(() => '')).trim() || cwd);
    return worktrees.get(cwd)!;
  }

  async function activityOf(sessionId: string, path: string) {
    let a = activity.get(sessionId);
    if (!a) {
      const size = existsSync(path) ? statSync(path).size : 0;
      a = { tail: createTail(path, Math.max(0, size - FIRST_READ_BYTES)), files: new Map(), lastPrompt: null, lastAt: null };
      activity.set(sessionId, a);
    }
    for (const e of await a.tail.read()) {
      if (e.kind === 'assistant') for (const f of e.files) a.files.set(f, e.at);
      if (e.kind === 'user' && !e.fromSession) a.lastPrompt = clip(e.text, 200);
      if ((e.kind === 'assistant' || e.kind === 'user') && e.at > (a.lastAt ?? 0)) a.lastAt = e.at;
    }
    const since = now() - RECENT_MS;
    for (const [f, at] of a.files) if (at < since) a.files.delete(f);
    return a;
  }

  async function build(): Promise<ChatEntry[]> {
    const raw: any[] = JSON.parse(await d.exec(['claude', 'agents', '--json']));
    const devs: any = d.devs === false ? null : await d.exec(['devs', 'status', '--json']).then(JSON.parse).catch(() => null);
    const stacks: Record<string, any> = devs?.stacks ?? {};
    const selected: string | null = devs?.ui?.selected_stack ?? null;
    const sharedWorktree: string | null = devs?.ui?.shared?.worktree ?? null;
    const out: ChatEntry[] = [];
    for (const r of raw) {
      if (!r?.sessionId || !r.cwd || d.skip?.(String(r.cwd))) continue;
      const automated = isAutomated(String(r.cwd), d.home);
      if (automated && !d.includeAutomated) continue;
      const worktree = await worktreeOf(r.cwd);
      const stack = Object.entries(stacks).find(([, s]) => s?.session_pid === r.pid)?.[0] ?? null;
      const transcript = transcriptPath(r.cwd, r.sessionId, d.home);
      const a = await activityOf(r.sessionId, transcript);
      out.push({
        sessionId: r.sessionId,
        pid: r.pid ?? 0,
        name: r.name ?? r.sessionId.slice(0, 8),
        cwd: r.cwd,
        kind: r.kind === 'interactive' ? 'interactive' : 'bg',
        status: (r.status ?? 'idle') as ChatStatus,
        statusAt: r.statusUpdatedAt ?? now(),
        transcript,
        worktree,
        stack,
        purpose: stack ? (stacks[stack]?.purpose?.title ?? null) : null,
        served: (stack !== null && stack === selected) || worktree === sharedWorktree,
        recentFiles: [...a.files.keys()],
        lastPrompt: a.lastPrompt,
        metisOpened: d.isOpenedByMetis?.(r.sessionId) ?? false,
        startedAt: r.startedAt ?? 0,
        automated,
        lastActivityAt: a.lastAt,
      });
    }
    // Chats and folders no longer listed are forgotten, so a long-running reader stays small.
    const listed = new Set(raw.map((r) => r?.sessionId));
    for (const id of activity.keys()) if (!listed.has(id)) activity.delete(id);
    const cwds = new Set(raw.map((r) => r?.cwd));
    for (const cwd of worktrees.keys()) if (!cwds.has(cwd)) worktrees.delete(cwd);
    return out;
  }

  return {
    async list(): Promise<ChatEntry[]> {
      if (!cached || now() - cached.at > CACHE_MS) cached = { at: now(), list: await build() };
      return cached.list;
    },
  };
}
