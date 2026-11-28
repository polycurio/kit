// Reads Claude Code session transcripts (JSONL written by the harness, not the model), incrementally.
import { existsSync, readdirSync, statSync } from 'node:fs';
import { join } from 'node:path';
import type { TEntry, Usage } from './types';

const FILE_KEYS = ['file_path', 'path', 'notebook_path'] as const;
const PEER = /^Another Claude session sent a message:|<cross-session-message|<task-notification>/;

const num = (v: unknown) => (typeof v === 'number' ? v : 0);

function usageOf(u: any): Usage | null {
  if (!u || typeof u !== 'object') return null;
  const written = num(u.cache_creation_input_tokens);
  const cc = u.cache_creation;
  const write1h = cc ? num(cc.ephemeral_1h_input_tokens) : 0;
  const write5m = cc ? num(cc.ephemeral_5m_input_tokens) : written;
  return { input: num(u.input_tokens), cacheWrite5m: write5m, cacheWrite1h: write1h, cacheRead: num(u.cache_read_input_tokens), output: num(u.output_tokens) };
}

const str = (v: unknown) => (typeof v === 'string' ? v : null);

const time = (d: any) => (d.timestamp ? Date.parse(d.timestamp) : 0);

export function parseLine(line: string): TEntry | null {
  let d: any;
  try {
    d = JSON.parse(line);
  } catch {
    return null;
  }
  const at = time(d);
  switch (d?.type) {
    case 'queue-operation':
      if (d.operation === 'enqueue') {
        const content = String(d.content ?? '');
        return { kind: 'enqueue', at, content, fromName: /from-name="([^"]*)"/.exec(content)?.[1] ?? null };
      }
      return d.operation === 'dequeue' ? { kind: 'dequeue', at } : null;
    case 'permission-mode':
      return d.permissionMode ? { kind: 'mode', at, mode: d.permissionMode } : null;
    case 'system':
      if (d.subtype === 'turn_duration') return { kind: 'turn-end', at };
      if (d.subtype === 'informational' && String(d.content ?? '').startsWith('Held peer message')) return { kind: 'held', at, text: String(d.content) };
      return null;
    case 'user': {
      const c = d.message?.content;
      if (typeof c !== 'string') return null; // tool results and attachments are not prompts
      return { kind: 'user', at, text: c, fromSession: PEER.test(c) };
    }
    case 'assistant': {
      const parts: any[] = Array.isArray(d.message?.content) ? d.message.content : [];
      const files: string[] = [];
      const sent: { to: string; text: string }[] = [];
      const text: string[] = [];
      for (const p of parts) {
        if (p?.type === 'text' && p.text) text.push(p.text);
        if (p?.type !== 'tool_use') continue;
        if (p.name === 'SendMessage' && p.input?.to) sent.push({ to: String(p.input.to), text: String(p.input.message ?? '') });
        for (const k of FILE_KEYS) if (typeof p.input?.[k] === 'string') files.push(p.input[k]);
      }
      return {
        kind: 'assistant',
        at,
        text: text.join('\n'),
        files,
        sent,
        model: str(d.message?.model),
        messageId: str(d.message?.id),
        requestId: str(d.requestId),
        usage: usageOf(d.message?.usage),
      };
    }
    default:
      return null;
  }
}

export function createTail(path: string, offset = 0, needle?: string) {
  let pos = offset;
  return {
    // Each entry comes with the byte offset just past its line, so a reader can resume mid-batch.
    // maxBytes caps what is loaded: the window ends on a line boundary and grows only when one line is longer than it.
    // needle skips lines (tested on the raw bytes, before decoding) that do not contain it.
    async readAt(maxBytes = Infinity): Promise<{ e: TEntry; end: number }[]> {
      if (!existsSync(path)) return [];
      const file = Bun.file(path);
      const size = file.size;
      let win = Math.min(maxBytes, size - pos);
      if (win <= 0) return [];
      let buf: Buffer;
      let last: number;
      for (;;) {
        buf = Buffer.from(await file.slice(pos, pos + win).arrayBuffer());
        last = buf.lastIndexOf(0x0a);
        if (last >= 0 || pos + win >= size) break;
        win *= 2;
      }
      if (last < 0) return [];
      const out: { e: TEntry; end: number }[] = [];
      let start = 0;
      while (start <= last) {
        const nl = buf.indexOf(0x0a, start);
        const raw = buf.subarray(start, nl);
        const e = nl > start && (!needle || raw.includes(needle)) ? parseLine(raw.toString('utf8')) : null;
        if (e) out.push({ e, end: pos + nl + 1 });
        start = nl + 1;
      }
      pos += last + 1;
      return out;
    },
    async read(maxBytes?: number): Promise<TEntry[]> {
      return (await this.readAt(maxBytes)).map((x) => x.e);
    },
    offset: () => pos,
  };
}

// Every session transcript under ~/.claude/projects/<folder>/<session>.jsonl, skipping stray files like .DS_Store.
export function listTranscripts(root: string): { path: string; mtimeMs: number; size: number }[] {
  const out: { path: string; mtimeMs: number; size: number }[] = [];
  let dirs: string[] = [];
  try {
    dirs = readdirSync(root);
  } catch {
    return out;
  }
  for (const d of dirs) {
    const dir = join(root, d);
    if (!statSync(dir).isDirectory()) continue;
    for (const f of readdirSync(dir)) {
      if (!f.endsWith('.jsonl')) continue;
      const st = statSync(join(dir, f));
      if (st.isFile()) out.push({ path: join(dir, f), mtimeMs: st.mtimeMs, size: st.size });
    }
  }
  return out;
}
