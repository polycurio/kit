export type Exec = (cmd: string[]) => Promise<string>;

export type Usage = { input: number; cacheWrite5m: number; cacheWrite1h: number; cacheRead: number; output: number };

export type TEntry =
  | { kind: 'enqueue'; at: number; content: string; fromName: string | null }
  | { kind: 'dequeue'; at: number }
  | { kind: 'held'; at: number; text: string }
  | { kind: 'mode'; at: number; mode: string }
  | { kind: 'user'; at: number; text: string; fromSession: boolean }
  | { kind: 'assistant'; at: number; text: string; files: string[]; sent: { to: string; text: string }[]; model: string | null; messageId: string | null; requestId: string | null; usage: Usage | null }
  | { kind: 'turn-end'; at: number };

export type ChatStatus = 'busy' | 'shell' | 'idle' | 'waiting' | 'working';

export type ChatEntry = {
  sessionId: string;
  pid: number;
  name: string;
  cwd: string;
  kind: 'interactive' | 'bg';
  status: ChatStatus;
  statusAt: number;
  transcript: string;
  worktree: string | null;
  stack: string | null;
  purpose: string | null;
  served: boolean;
  recentFiles: string[];
  lastPrompt: string | null;
  metisOpened: boolean;
  startedAt: number;
  automated: boolean;
  // When the transcript last had a prompt or a reply; null when none was seen.
  lastActivityAt: number | null;
};

export const isFree = (s: ChatStatus) => s === 'idle' || s === 'waiting';
