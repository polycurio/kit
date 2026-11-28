// Code-map baseline (metis docs/designs/code-map.md, D8): per Claude chat, what searching cost before the footer
// existed. Search and Read tokens are estimated from tool-result characters (4 per token); Explore tokens are the
// subagent totals Claude Code records. Edits feed a count of collisions: two chats editing the same file of the
// same repo within two hours. Reads transcripts only; writes nothing.
import { closeSync, existsSync, openSync, readFileSync, readSync, statSync } from 'node:fs';
import { dirname, join, relative, resolve } from 'node:path';
import { StringDecoder } from 'node:string_decoder';
import { isAutomated } from '../read/automated';
import { listTranscripts } from '../read/transcript';

const EDITS = new Set(['Edit', 'Write', 'MultiEdit', 'NotebookEdit']);
const SEARCH_CMD = /^(?:cd\s+\S+\s*&&\s*)?(grep|rg|find)\s/;
const CHARS_PER_TOKEN = 4;
export const COLLISION_MS = 2 * 3600_000;

export type Edit = { repo: string; path: string; at: number };
export type SessionStats = {
  session: string;
  cwd: string;
  realm: string;
  searches: number;
  searchTokens: number;
  reads: number;
  readTokens: number;
  explores: number;
  exploreTokens: number;
  edits: Edit[];
};

export type RepoOf = (file: string) => { key: string; root: string; owner: string } | null;

/** The repo a path is in: key is the absolute git common dir, owner the remote's GitHub owner. No subprocess. */
export function gitRepoOf(): RepoOf {
  const cache = new Map<string, ReturnType<RepoOf>>();
  return (file) => {
    for (let dir = dirname(resolve(file)); dir !== dirname(dir); dir = dirname(dir)) {
      if (cache.has(dir)) return cache.get(dir)!;
      const git = join(dir, '.git');
      if (!existsSync(git)) continue;
      let common = git;
      try {
        if (statSync(git).isFile()) {
          const gitdir = resolve(dir, readFileSync(git, 'utf8').match(/gitdir:\s*(.+)/)?.[1]?.trim() ?? '');
          const c = join(gitdir, 'commondir');
          common = existsSync(c) ? resolve(gitdir, readFileSync(c, 'utf8').trim()) : gitdir;
        }
      } catch {
        return null;
      }
      let owner = 'unknown';
      try {
        owner = readFileSync(join(common, 'config'), 'utf8').match(/url\s*=\s*\S*github\.com[:/]([^/\s]+)\//)?.[1] ?? 'unknown';
      } catch {}
      const r = { key: common, root: dir, owner };
      cache.set(dir, r);
      return r;
    }
    return null;
  };
}

const resultChars = (content: unknown): number =>
  typeof content === 'string'
    ? content.length
    : Array.isArray(content)
      ? content.reduce((n, b: any) => n + (typeof b?.text === 'string' ? b.text.length : 0), 0)
      : 0;

/** A file's lines, read 1 MB at a time so a long transcript never sits in memory whole. A line longer than
 *  `maxLine` (an inlined image, a huge tool result) is skipped rather than held. */
export function* readLines(path: string, chunk = 1 << 20, maxLine = 8 << 20): Generator<string> {
  const fd = openSync(path, 'r');
  const buf = Buffer.alloc(chunk);
  const text = new StringDecoder('utf8'); // a character split across two chunks is kept whole
  let rest = '';
  let skipping = false;
  try {
    for (let n; (n = readSync(fd, buf, 0, chunk, null)) > 0; ) {
      const parts = (rest + text.write(buf.subarray(0, n))).split('\n');
      rest = parts.pop()!;
      if (skipping && parts.length) (parts.shift(), (skipping = false));
      yield* parts;
      if (rest.length > maxLine) (rest = ''), (skipping = true);
    }
    rest += text.end();
    if (rest && !skipping) yield rest;
  } finally {
    closeSync(fd);
  }
}

const CWD = /"cwd":"([^"]+)"/;
const TOOL_USE_ID = /"tool_use_id":"([^"]+)"/g;

/** One transcript's lines into its stats. Only lines with a tool call or result are parsed; others are skipped. */
export function measure(session: string, lines: Iterable<string>, repoOf: RepoOf): SessionStats {
  const s: SessionStats = { session, cwd: '', realm: 'unknown', searches: 0, searchTokens: 0, reads: 0, readTokens: 0, explores: 0, exploreTokens: 0, edits: [] };
  const calls = new Map<string, { kind: 'search' | 'read' | 'other' }>();
  const owners = new Map<string, number>();
  for (const line of lines) {
    if (!s.cwd) s.cwd = CWD.exec(line)?.[1] ?? '';
    const use = line.includes('"tool_use"') && line.includes('"type":"assistant"');
    if (!use) {
      // A result is parsed only when it answers a search or a Read, or is an Explore run; most are skipped unread.
      if (!line.includes('"tool_result"')) continue;
      const ids = [...line.matchAll(TOOL_USE_ID)].map((m) => m[1]!);
      if (!line.includes('"agentType":"Explore"') && !ids.some((id) => calls.get(id)?.kind !== 'other' && calls.has(id))) continue;
    }
    let d: any;
    try {
      d = JSON.parse(line);
    } catch {
      continue;
    }
    const at = d.timestamp ? Date.parse(d.timestamp) : 0;
    const parts: any[] = Array.isArray(d.message?.content) ? d.message.content : [];
    if (d.type === 'assistant') {
      for (const p of parts) {
        if (p?.type !== 'tool_use') continue;
        const name = String(p.name);
        const search = name === 'Grep' || name === 'Glob' || (name === 'Bash' && SEARCH_CMD.test(String(p.input?.command ?? '').trim()));
        calls.set(p.id, { kind: search ? 'search' : name === 'Read' ? 'read' : 'other' });
        if (search) s.searches++;
        if (name === 'Read') s.reads++;
        const file = p.input?.file_path ?? p.input?.path;
        const r = typeof file === 'string' ? repoOf(file) : null;
        if (r) owners.set(r.owner, (owners.get(r.owner) ?? 0) + 1);
        if (r && EDITS.has(name) && typeof p.input?.file_path === 'string') s.edits.push({ repo: r.key, path: relative(r.root, resolve(file)), at });
      }
    }
    if (d.type === 'user') {
      for (const p of parts) {
        if (p?.type !== 'tool_result') continue;
        const tokens = Math.ceil(resultChars(p.content) / CHARS_PER_TOKEN);
        const kind = calls.get(p.tool_use_id)?.kind;
        if (kind === 'search') s.searchTokens += tokens;
        if (kind === 'read') s.readTokens += tokens;
      }
      const r = d.toolUseResult;
      if (r && typeof r === 'object' && r.agentType === 'Explore') {
        s.explores++;
        s.exploreTokens += Number(r.totalTokens) || 0;
      }
    }
  }
  // The repo of the working folder; a chat started above the repos (main-repos) takes the owner it touched most.
  const own = s.cwd ? repoOf(join(s.cwd, '_'))?.owner : undefined;
  s.realm = own ?? [...owners].sort((a, b) => b[1] - a[1])[0]?.[0] ?? 'unknown';
  return s;
}

/** Pairs of different chats that edited the same repo file within the collision window. */
export function collisions(all: SessionStats[], windowMs = COLLISION_MS): number {
  const byFile = new Map<string, { session: string; at: number }[]>();
  for (const s of all) for (const e of s.edits) {
    const k = `${e.repo}\0${e.path}`;
    (byFile.get(k) ?? byFile.set(k, []).get(k)!).push({ session: s.session, at: e.at });
  }
  let n = 0;
  for (const list of byFile.values()) {
    const seen = new Set<string>();
    for (const a of list) for (const b of list) {
      if (a.session >= b.session || Math.abs(a.at - b.at) > windowMs) continue;
      seen.add(`${a.session}\0${b.session}`);
    }
    n += seen.size;
  }
  return n;
}

export type RealmSummary = { realm: string; sessions: number; perSession: { searchTokens: number; readTokens: number; exploreTokens: number; searches: number; explores: number } };

export function summarise(all: SessionStats[]): RealmSummary[] {
  const by = new Map<string, SessionStats[]>();
  for (const s of all) (by.get(s.realm) ?? by.set(s.realm, []).get(s.realm)!).push(s);
  const avg = (xs: SessionStats[], f: (s: SessionStats) => number) => Math.round(xs.reduce((n, s) => n + f(s), 0) / xs.length);
  return [...by].map(([realm, xs]) => ({
    realm,
    sessions: xs.length,
    perSession: {
      searchTokens: avg(xs, (s) => s.searchTokens),
      readTokens: avg(xs, (s) => s.readTokens),
      exploreTokens: avg(xs, (s) => s.exploreTokens),
      searches: avg(xs, (s) => s.searches),
      explores: avg(xs, (s) => s.explores),
    },
  })).sort((a, b) => b.sessions - a.sessions);
}

/** Every chat of his under a projects folder; automated sessions (by their cwd) are left out. */
export function baseline(projectsDir: string, home: string, repoOf: RepoOf = gitRepoOf()) {
  const all: SessionStats[] = [];
  for (const t of listTranscripts(projectsDir)) {
    // The working folder is on the first lines; an automated chat (most of the folder's bytes) is never read further.
    let cwd = '';
    for (const line of readLines(t.path, 64 << 10)) if ((cwd = CWD.exec(line)?.[1] ?? '')) break;
    if (!cwd || isAutomated(cwd, home)) continue;
    const s = measure(t.path.slice(t.path.lastIndexOf('/') + 1, -6), readLines(t.path), repoOf);
    if (!s.cwd || isAutomated(s.cwd, home)) continue;
    all.push(s);
  }
  return { sessions: all.length, realms: summarise(all), collisions: collisions(all) };
}

if (import.meta.main) {
  const home = process.env.HOME ?? '';
  console.log(JSON.stringify(baseline(process.argv[2] ?? join(home, '.claude/projects'), home), null, 2));
}
