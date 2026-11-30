// The search footer (metis docs/designs/code-map.md, T4): after a search, one short note on what the matched
// folders are for, beside the tool result. It reads the paths a search found, finds each one's area in the map and
// says each area once per chat (and subagent). Before those, it names any other live chat that edited a matched
// file in the last 2 hours (a collision). Anything unexpected means no footer; it never changes the result.
import { statSync } from 'node:fs';
import { basename, dirname, join, relative, resolve } from 'node:path';
import { isAutomated } from '../read/automated';
import { gitRepoOf, type RepoOf } from './repo';
import type { Area, MapStore } from './store';

const MAX_PATHS = 200;
const MAX_LINES = 5000;
const MAX_AREAS = 5;
const MAX_CHARS = 600; // about 150 tokens
const BUDGET_MS = 40;
const TTL_MS = 86_400_000;
const COLLIDE_MS = 2 * 3600_000;
const MAX_COLLISIONS = 3;
const FILTERS = new Set(['head', 'tail', 'grep', 'cut', 'sort', 'uniq']);
const SEPARATORS = new Set(['&&', '||', ';', '&']);

export type HookInput = {
  session_id?: string;
  agent_id?: string;
  cwd?: string;
  tool_name?: string;
  tool_input?: any;
  tool_response?: any;
};

/** Shell words and operators, quotes removed. Good enough to read a search command; it never runs one. */
export function tokens(cmd: string): string[] | null {
  const out: string[] = [];
  let cur = '';
  let word = false;
  const flush = () => (word && out.push(cur), (cur = ''), (word = false));
  for (let i = 0; i < cmd.length; ) {
    const c = cmd[i]!;
    if (c === "'" || c === '"') {
      let j = i + 1;
      for (; j < cmd.length && cmd[j] !== c; j++) {
        if (c === '"' && cmd[j] === '\\' && j + 1 < cmd.length) j++;
        cur += cmd[j];
      }
      if (j >= cmd.length) return null;
      word = true;
      i = j + 1;
      continue;
    }
    if (c === '\\' && i + 1 < cmd.length) {
      cur += cmd[i + 1];
      word = true;
      i += 2;
      continue;
    }
    if (/\s/.test(c)) {
      flush();
      i++;
      continue;
    }
    const op = /^(\|\||&&|\||;|&|\d?>>?|<)/.exec(cmd.slice(i))?.[0];
    if (op && !(word && /^\d/.test(op))) {
      flush();
      out.push(op);
      i += op.length;
      continue;
    }
    cur += c;
    word = true;
    i++;
  }
  flush();
  return out;
}

/** A Bash search the footer reads: grep, rg or find first (after an optional `cd dir &&`), redirections allowed,
 *  then only filters that keep each line's path (head, tail, grep, cut, sort, uniq). Anything else is null. */
export function bashSearch(cmd: string, cwd: string, home: string): { tool: string; args: string[]; cwd: string } | null {
  const t = tokens(cmd.trim());
  if (!t?.length) return null;
  let i = 0;
  if (t[0] === 'cd' && t[1] && t[2] === '&&') {
    cwd = resolve(cwd, t[1].replace(/^~(?=\/|$)/, home));
    i = 3;
  }
  const tool = t[i];
  if (tool !== 'grep' && tool !== 'rg' && tool !== 'find') return null;
  const args: string[] = [];
  let j = i + 1;
  for (; j < t.length && t[j] !== '|'; j++) {
    if (SEPARATORS.has(t[j]!)) return null;
    if (/^\d?>>?$|^<$/.test(t[j]!)) j++;
    else args.push(t[j]!);
  }
  while (j < t.length) {
    if (!FILTERS.has(t[j + 1] ?? '')) return null;
    for (j += 2; j < t.length && t[j] !== '|'; j++) if (SEPARATORS.has(t[j]!)) return null;
  }
  return { tool, args, cwd };
}

const kind = (p: string): 'file' | 'dir' | null => {
  try {
    const s = statSync(p);
    return s.isFile() ? 'file' : s.isDirectory() ? 'dir' : null;
  } catch {
    return null;
  }
};

/** Paths in search output: a line's text up to its first `:` (grep and rg), up to `-N-` (context lines), or the
 *  whole line (find, -l). Only paths that exist are kept, so matched text is never taken for a path. */
function outputPaths(text: string, cwd: string, out: Set<string>) {
  let n = 0;
  for (const line of text.split('\n')) {
    if (out.size >= MAX_PATHS || ++n > MAX_LINES) break;
    if (!line || line === '--') continue;
    const colon = line.indexOf(':');
    const dash = /^(.+?)-\d+-/.exec(line)?.[1];
    for (const c of [colon > 0 ? line.slice(0, colon) : null, dash, line]) {
      if (!c) continue;
      const p = resolve(cwd, c);
      if (out.has(p) || kind(p)) {
        out.add(p);
        break;
      }
    }
  }
}

const texts = (r: any): string[] =>
  typeof r === 'string' ? [r] : r && typeof r === 'object' ? [Array.isArray(r.filenames) ? r.filenames.join('\n') : '', r.content, r.stdout].filter((x) => typeof x === 'string') : [];

/** The absolute paths a Grep, Glob or Bash search matched, at most 200; empty for any other tool or form. */
export function matchedPaths(input: HookInput, home: string): string[] {
  const cwd = input.cwd ?? '';
  const out = new Set<string>();
  if (input.tool_name === 'Grep' || input.tool_name === 'Glob') {
    const target = typeof input.tool_input?.path === 'string' ? resolve(cwd, input.tool_input.path) : null;
    if (input.tool_name === 'Grep' && target && kind(target) === 'file') return [target];
    for (const t of texts(input.tool_response)) outputPaths(t, target ?? cwd, out);
    return [...out];
  }
  if (input.tool_name !== 'Bash') return [];
  const s = bashSearch(String(input.tool_input?.command ?? ''), cwd, home);
  if (!s) return [];
  const flags = s.args.filter((a) => /^-/.test(a));
  const words = s.args.filter((a) => !/^-/.test(a)).map((a) => resolve(s.cwd, a));
  if (s.tool === 'find') {
    if (s.args.some((a) => /^-(exec|execdir|ok|delete|print0|printf|fprint)/.test(a))) return [];
  } else {
    if (flags.some((f) => /^-[a-zA-Z]*[cL]/.test(f) || /^--(count|files-without-match)/.test(f))) return [];
    const files = words.filter((w) => kind(w) === 'file');
    const single = files.length === 1 && !words.some((w) => kind(w) === 'dir');
    if (single || flags.some((f) => /^-[a-zA-Z]*h/.test(f) || f === '--no-filename')) return files.slice(0, MAX_PATHS);
  }
  for (const t of texts(input.tool_response)) outputPaths(t, s.cwd, out);
  return [...out];
}

const sourceOf = (a: Area) => {
  if (a.note) return 'his note';
  const p = a.purpose!;
  return p.source === 'skill' ? `skill ${basename(dirname(p.ref))}` : p.ref;
};

export type Unknown = { label: string; path: string };

/** Another live chat, as the chat list knows it: what it edited and when. Whoever supplies the list leaves out
 *  sessions that cannot collide; the footer also skips automated ones by cwd. */
export type Other = { sessionId: string; name: string; cwd: string; worktree: string | null; purpose: string | null; edits: { path: string; at: number }[] };

const ago = (ms: number) => {
  const m = Math.max(1, Math.round(ms / 60_000));
  return m < 60 ? `${m} min ago` : `${Math.round(m / 6) / 10} h ago`;
};
const HINT = (u: Unknown[]) => `nothing known yet about ${u.map((x) => x.label).join(', ')}. If you work out what one is for, suggest a one-line note on it to the user.`;

/** The footer as Claude Code PostToolUse output, or '' for none. Shown state lives in memory for a day. Every match
 *  in an area with nothing known is counted in the store (what drafts are made from); `hint` words the one-time
 *  line about those areas. */
export function createFooter(d: { store: MapStore; home: string; repoOf?: RepoOf; now?: () => number; budgetMs?: number; automated?: (cwd: string) => boolean; hint?: (u: Unknown[]) => string; others?: () => Other[] | null }) {
  const repoOf = d.repoOf ?? gitRepoOf();
  const automated = d.automated ?? ((cwd: string) => isAutomated(cwd, d.home));
  const now = d.now ?? Date.now;
  const shown = new Map<string, { at: number; areas: Set<string>; hinted: boolean; collided: Map<string, number> }>();

  /** Lines for matched files another live chat edited in the last 2 hours, at most 3. A (file, chat) pair is said
   *  again only after that chat edits the file again. */
  function collisions(input: HookInput, files: Map<string, string>, said: Map<string, number>, t: number, over: () => boolean): string[] {
    const out: { line: string; at: number }[] = [];
    for (const o of d.others?.() ?? []) {
      if (o.sessionId === input.session_id || automated(o.cwd)) continue;
      const last = new Map<string, { at: number; root: string }>();
      for (const e of o.edits) {
        if (over()) return [];
        if (t - e.at > COLLIDE_MS) continue;
        const r = repoOf(e.path);
        const k = r && `${r.key}\0${relative(r.root, e.path)}`;
        if (k && files.has(k) && e.at > (last.get(k)?.at ?? 0)) last.set(k, { at: e.at, root: r.root });
      }
      for (const [k, { at, root }] of last) {
        const pair = `${k}\0${o.sessionId}`;
        if ((said.get(pair) ?? -1) >= at) continue;
        said.set(pair, at);
        // The worktree the edit was made in, which can differ from the one the chat started in; the purpose is the
        // chat's worktree's, so it is said only when they are the same.
        const purpose = root === o.worktree && o.purpose ? ` (${o.purpose})` : '';
        const where = o.worktree ? ` in ${basename(root)}${purpose}` : '';
        out.push({ line: `- ${files.get(k)} was edited ${ago(t - at)} by the ${o.name} chat${where}`, at });
      }
    }
    return out.sort((a, b) => b.at - a.at).slice(0, MAX_COLLISIONS).map((c) => c.line);
  }

  function footer(input: HookInput): string {
    const start = performance.now();
    const over = () => performance.now() - start > (d.budgetMs ?? BUDGET_MS);
    if (!input?.session_id || !input.cwd || automated(input.cwd)) return '';
    const paths = matchedPaths(input, d.home);
    if (!paths.length) return '';
    const found = new Map<string, { area: Area; root: string; key: string; hits: number }>();
    const files = new Map<string, string>();
    for (const p of paths) {
      if (over()) return '';
      const r = repoOf(p);
      if (!r) continue;
      let rel = relative(r.root, p);
      if (!rel || rel.startsWith('..')) continue;
      if (kind(p) === 'dir') rel = join(rel, '_');
      else files.set(`${r.key}\0${rel}`, rel);
      const area = d.store.lookup(r.key, rel);
      if (!area) continue;
      const k = `${r.key}\0${area.area}`;
      const f = found.get(k);
      if (f) f.hits++;
      else found.set(k, { area, root: r.root, key: r.key, hits: 1 });
    }
    for (const f of found.values()) if (!f.area.purpose && !f.area.note) d.store.searched(f.key, f.area.area, f.root);
    const t = now();
    for (const [k, s] of shown) if (t - s.at > TTL_MS) shown.delete(k);
    const key = `${input.session_id}\0${input.agent_id ?? ''}`;
    const state = shown.get(key) ?? { at: t, areas: new Set<string>(), hinted: false, collided: new Map<string, number>() };
    state.at = t;
    shown.set(key, state);
    const clash = files.size ? collisions(input, files, state.collided, t, over) : [];
    const fresh = [...found].filter(([k]) => !state.areas.has(k)).sort((a, b) => b[1].hits - a[1].hits).slice(0, MAX_AREAS);
    if (!fresh.length && !clash.length) return '';
    const roots = new Set([...found.values()].map((f) => f.root));
    const label = (f: { area: Area; root: string }) => (roots.size > 1 ? `${basename(f.root)}/${f.area.area}` : f.area.area);
    const lines: string[] = [];
    const unknown: Unknown[] = [];
    for (const [k, f] of fresh) {
      state.areas.add(k);
      const text = f.area.note?.text ?? f.area.purpose?.text;
      if (text) lines.push(`- ${label(f)}: ${text} (${sourceOf(f.area)})`);
      else unknown.push({ label: label(f), path: join(f.root, f.area.area) });
    }
    if (unknown.length && !state.hinted) {
      state.hinted = true;
      lines.push(`- ${(d.hint ?? HINT)(unknown)}`);
    }
    if (!lines.length && !clash.length) return '';
    const parts = [
      ...(clash.length ? [`Other live chats edited matched files in the last 2 hours:\n${clash.join('\n')}`] : []),
      ...(lines.length ? [`Code map, what the matched folders are for:\n${lines.join('\n')}`] : []),
    ];
    let text = parts.join('\n');
    if (text.length > MAX_CHARS) text = `${text.slice(0, MAX_CHARS - 1)}…`;
    return JSON.stringify({ hookSpecificOutput: { hookEventName: 'PostToolUse', additionalContext: text } });
  }

  return (input: HookInput): string => {
    try {
      return footer(input);
    } catch {
      return '';
    }
  };
}
