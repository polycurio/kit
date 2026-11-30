// What an area is for (metis docs/designs/code-map.md, T3, D9). In order: his note (kept in the store, never
// derived), the directory's own README.md or CLAUDE.md (first heading and first sentence), then an ADR or skill
// that names the directory's path. Commit words are never used; an area with no source has no purpose row.
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { homedir } from 'node:os';
import { isAbsolute, join, relative } from 'node:path';
import { ancestors, type MapStore, type Purpose } from './store';

const MAX = 160;
export const ADR_DIRS = ['docs/decisions', 'docs/adr'];

const cut = (t: string) => (t.length > MAX ? `${t.slice(0, MAX - 1).trimEnd()}…` : t);
const plain = (t: string) =>
  t.replace(/!\[[^\]]*\]\([^)]*\)/g, '').replace(/\[([^\]]*)\]\([^)]*\)/g, '$1').replace(/[*_`]/g, '').replace(/\s+/g, ' ').trim();
const sentence = (t: string) => t.match(/^.*?[.!?](?=\s|$)/)?.[0] ?? t;

function frontmatter(text: string): { meta: Record<string, string>; body: string } {
  const m = text.match(/^---\r?\n([\s\S]*?)\r?\n---\r?\n?/);
  if (!m) return { meta: {}, body: text };
  const meta: Record<string, string> = {};
  for (const line of m[1]!.split('\n')) {
    const kv = line.match(/^(\w[\w-]*):\s*(.*)$/);
    if (kv) meta[kv[1]!] = kv[2]!.trim().replace(/^(['"])(.*)\1$/, '$2');
  }
  return { meta, body: text.slice(m[0].length) };
}

/** A README or CLAUDE.md as one line: its first heading and the first sentence of its first paragraph. */
export function docLine(text: string): string | null {
  const lines = frontmatter(text).body.split('\n');
  let heading = '';
  const para: string[] = [];
  let fence = false;
  for (const raw of lines) {
    const line = raw.trim();
    if (line.startsWith('```')) {
      fence = !fence;
      if (para.length) break;
      continue;
    }
    if (fence) continue;
    if (!line) {
      if (para.length) break;
      continue;
    }
    const h = line.match(/^#{1,6}\s+(.*)$/);
    if (h) {
      if (para.length) break;
      if (!heading) heading = plain(h[1]!);
      continue;
    }
    if (/^(<|\||\[!\[|!\[|---|===)/.test(line)) continue; // html, tables, badges, images, rules
    para.push(line.replace(/^(>|[-*+]|\d+\.)\s+/, ''));
  }
  const first = para.length ? sentence(plain(para.join(' '))) : '';
  if (heading && first) return cut(`${heading}: ${first}`);
  return heading || first ? cut(heading || first) : null;
}

/** The directory's own README.md, else its CLAUDE.md. */
export function ownDoc(root: string, area: string): Purpose | null {
  for (const [name, source] of [['README.md', 'readme'], ['CLAUDE.md', 'claude']] as const) {
    const file = join(root, area, name);
    try {
      const line = docLine(readFileSync(file, 'utf8'));
      if (line) return { text: line, source, ref: `${area}/${name}` };
    } catch {}
  }
  return null;
}

const PATH = /[~\w@.\-]*\/(?:[\w@.\-]+\/?)*/g;

/** The repo directories a text names exactly (a file path does not name the directory it is in). A text from
 *  outside the repo (a global skill) names them only by absolute or ~ path: its relative paths (`docs/`, `scripts/`)
 *  mean some other repo. Hidden directories (.git, .claude) are never named. */
function namedDirs(text: string, root: string, home: string, relativeOk: boolean): string[] {
  const out = new Set<string>();
  for (const [token] of text.matchAll(PATH)) {
    const t = token.replace(/[.]+$/, '').replace(/\/$/, '').replace(/^\.\//, '');
    const abs = t.startsWith('~/') ? join(home, t.slice(2)) : isAbsolute(t) ? t : relativeOk ? join(root, t) : '';
    const rel = abs && relative(root, abs);
    if (!rel || rel.startsWith('..') || isAbsolute(rel) || rel.split('/').some((s) => s.startsWith('.'))) continue;
    try {
      if (statSync(abs).isDirectory()) out.add(rel);
    } catch {}
  }
  return [...out];
}

const mdFiles = (dir: string) => {
  try {
    return readdirSync(dir).filter((f) => f.endsWith('.md') && f !== 'README.md').sort().reverse();
  } catch {
    return [];
  }
};

export type DocIndex = Map<string, Purpose>;

/** Directory → the ADR or skill that names it. The newest ADR that is not superseded or rejected wins, then the
 *  repo's own skills (`.claude/skills`), then `skillDirs`; a skill is `<dir>/<name>/SKILL.md`, used by its one-line
 *  description. A skill names only directories below the top level: a top-level `scripts/` or `tests/` in a skill
 *  is where it runs, not what the folder is for. Built once per refresh of a worktree. */
export function docIndex(root: string, o: { adrDirs?: string[]; skillDirs?: string[]; home?: string } = {}): DocIndex {
  const home = o.home ?? homedir();
  const index: DocIndex = new Map();
  for (const dir of o.adrDirs ?? ADR_DIRS) {
    for (const f of mdFiles(join(root, dir))) {
      let text = '';
      try {
        text = readFileSync(join(root, dir, f), 'utf8');
      } catch {
        continue;
      }
      const { meta, body } = frontmatter(text);
      if (/^(superseded|rejected|deprecated)/i.test(meta.status ?? '')) continue;
      const title = plain(body.match(/^#\s+(.+)$/m)?.[1] ?? '');
      if (!title) continue;
      for (const d of namedDirs(body, root, home, true)) if (!index.has(d)) index.set(d, { text: cut(title), source: 'adr', ref: `${dir}/${f}` });
    }
  }
  const skills: [string, boolean][] = [[join(root, '.claude/skills'), true], ...(o.skillDirs ?? []).map((d): [string, boolean] => [d, false])];
  for (const [dir, relativeOk] of skills) {
    let names: string[] = [];
    try {
      names = readdirSync(dir).sort();
    } catch {}
    for (const name of names) {
      const file = join(dir, name, 'SKILL.md');
      let text = '';
      try {
        text = readFileSync(file, 'utf8');
      } catch {
        continue;
      }
      const { meta, body } = frontmatter(text);
      if (!meta.description) continue;
      const line = cut(sentence(plain(meta.description)));
      for (const d of namedDirs(body, root, home, relativeOk)) if (d.includes('/') && !index.has(d)) index.set(d, { text: line, source: 'skill', ref: file });
    }
  }
  return index;
}

export const derive = (root: string, area: string, index: DocIndex): Purpose | null => ownDoc(root, area) ?? index.get(area) ?? null;

export type Git = {
  /** Tracked files of a worktree, repo-relative; null when git fails. */
  files(root: string): string[] | null;
  /** Files changed between two commits, repo-relative; null when git fails (e.g. a new branch's zero commit). */
  diff(root: string, from: string, to: string): string[] | null;
};

/** A Git whose answers may come later. */
export type AsyncGit = { [K in keyof Git]: (...a: Parameters<Git[K]>) => ReturnType<Git[K]> | Promise<ReturnType<Git[K]>> };

const FILES = (root: string) => ['-C', root, 'ls-files', '-z'];
const DIFF = (root: string, from: string, to: string) => ['-C', root, 'diff', '--name-only', '-z', from, to];
const lines = (code: number | null, out: string) => (code === 0 ? out.split('\0').filter(Boolean) : null);
const run = (args: string[]) => {
  const r = Bun.spawnSync(['git', ...args], { stdout: 'pipe', stderr: 'ignore' });
  return lines(r.exitCode, r.stdout.toString());
};
const runAsync = async (args: string[]) => {
  const p = Bun.spawn(['git', ...args], { stdout: 'pipe', stderr: 'ignore' });
  const [out, code] = await Promise.all([new Response(p.stdout).text(), p.exited]);
  return lines(code, out);
};
export const git: Git = { files: (root) => run(FILES(root)), diff: (root, from, to) => run(DIFF(root, from, to)) };
/** The same answers without holding the thread while git runs (metis P-030: an idle job shares a thread with the
 *  search footer, and `git ls-files` took up to 590 ms on a busy Mac). */
export const gitAsync: AsyncGit = { files: (root) => runAsync(FILES(root)), diff: (root, from, to) => runAsync(DIFF(root, from, to)) };

/** `files`: the worktree's tracked files when the caller has listed them already. */
export type RefreshOptions = { adrDirs?: string[]; skillDirs?: string[]; home?: string; git?: Git; files?: string[] | null };

/** Re-derives the areas holding the changed paths (all of them with `full`), and writes them in one transaction.
 *  A changed ADR re-derives every area any ADR or skill names. Returns how many areas were looked at. */
export function refresh(store: MapStore, repo: string, root: string, changed: string[] | 'full', o: RefreshOptions = {}): number {
  const index = docIndex(root, o);
  const adrDirs = o.adrDirs ?? ADR_DIRS;
  const areas = new Set<string>();
  if (changed === 'full') {
    for (const f of (o.files !== undefined ? o.files : (o.git ?? git).files(root)) ?? []) for (const d of ancestors(f).slice(1)) areas.add(d);
    for (const d of index.keys()) areas.add(d);
    for (const d of store.areas(repo)) areas.add(d);
  } else {
    for (const raw of changed) {
      const p = isAbsolute(raw) ? relative(root, raw) : raw;
      if (!p || p.startsWith('..')) continue;
      for (const d of ancestors(p)) {
        if (d === p && !isDir(join(root, p))) continue;
        areas.add(d);
      }
      if (adrDirs.some((a) => p.startsWith(`${a}/`)) && p.endsWith('.md')) {
        for (const d of index.keys()) areas.add(d);
        for (const d of store.areas(repo, ['adr', 'skill'])) areas.add(d);
      }
    }
  }
  store.put(repo, new Map([...areas].map((a) => [a, derive(root, a, index)])));
  return areas.size;
}

const isDir = (p: string) => {
  try {
    return statSync(p).isDirectory();
  } catch {
    return false;
  }
};
