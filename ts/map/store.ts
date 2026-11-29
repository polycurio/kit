// The code map's store (metis docs/designs/code-map.md, T2): what each area of a repo is for, and his notes.
// Rows are keyed by (repo, area): repo is the git common dir, so every worktree of a repo shares them; area is a
// directory relative to the worktree root, never the root itself. One process (metis core) opens it; WAL keeps
// reads from waiting on a refresh.
import { Database } from 'bun:sqlite';

export type Source = 'readme' | 'claude' | 'adr' | 'skill';
/** ref is the file the text came from: repo-relative for a README, CLAUDE.md or ADR, absolute for a skill elsewhere. */
export type Purpose = { text: string; source: Source; ref: string };
export type Area = { area: string; purpose: Purpose | null; note: { text: string; at: number } | null };

const SCHEMA = `
CREATE TABLE IF NOT EXISTS purpose (repo TEXT NOT NULL, area TEXT NOT NULL, text TEXT NOT NULL, source TEXT NOT NULL,
  ref TEXT NOT NULL, at REAL NOT NULL, PRIMARY KEY (repo, area));
CREATE INDEX IF NOT EXISTS purpose_source ON purpose(repo, source);
CREATE TABLE IF NOT EXISTS notes (repo TEXT NOT NULL, area TEXT NOT NULL, text TEXT NOT NULL, at REAL NOT NULL,
  PRIMARY KEY (repo, area));
`;

/** The directories a repo-relative path sits in, nearest first, the path itself included; the root never. */
export function ancestors(path: string): string[] {
  const parts = path.split('/').filter((p) => p && p !== '.');
  const out: string[] = [];
  for (let n = parts.length; n >= 1; n--) out.push(parts.slice(0, n).join('/'));
  return out;
}

export type MapStore = ReturnType<typeof openMap>;

export function openMap(path: string, now: () => number = Date.now) {
  const db = new Database(path, { create: true });
  db.exec('PRAGMA journal_mode = WAL; PRAGMA busy_timeout = 100;');
  db.exec(SCHEMA);
  const upsert = db.query('INSERT OR REPLACE INTO purpose (repo, area, text, source, ref, at) VALUES (?, ?, ?, ?, ?, ?)');
  const drop = db.query('DELETE FROM purpose WHERE repo = ? AND area = ?');

  return {
    /** Writes derived purposes in one transaction; null removes the area's row. */
    put: db.transaction((repo: string, rows: Map<string, Purpose | null>) => {
      const at = now();
      for (const [area, p] of rows) p ? upsert.run(repo, area, p.text, p.source, p.ref, at) : drop.run(repo, area);
    }) as (repo: string, rows: Map<string, Purpose | null>) => void,

    /** Every area of a repo that has a derived purpose, optionally only those from some sources. */
    areas(repo: string, sources?: Source[]): string[] {
      const rows = sources
        ? db.query(`SELECT area FROM purpose WHERE repo = ? AND source IN (${sources.map(() => '?').join(',')})`).all(repo, ...sources)
        : db.query('SELECT area FROM purpose WHERE repo = ?').all(repo);
      return (rows as { area: string }[]).map((r) => r.area);
    },

    /** Sets an area's note, or removes it with null. */
    note(repo: string, area: string, text: string | null) {
      if (text === null) db.query('DELETE FROM notes WHERE repo = ? AND area = ?').run(repo, area);
      else db.query('INSERT OR REPLACE INTO notes (repo, area, text, at) VALUES (?, ?, ?, ?)').run(repo, area, text, now());
    },

    /** The area a repo-relative file belongs to: the nearest directory above it with a note or a purpose. With
     *  neither up to the root, its top-level directory with nothing known; a file at the root has no area (null). */
    lookup(repo: string, file: string): Area | null {
      const dirs = ancestors(file).slice(1);
      if (!dirs.length) return null;
      const marks = dirs.map(() => '?').join(',');
      const purposes = new Map((db.query(`SELECT area, text, source, ref FROM purpose WHERE repo = ? AND area IN (${marks})`).all(repo, ...dirs) as any[])
        .map((r) => [r.area, { text: r.text, source: r.source, ref: r.ref } as Purpose]));
      const notes = new Map((db.query(`SELECT area, text, at FROM notes WHERE repo = ? AND area IN (${marks})`).all(repo, ...dirs) as any[])
        .map((r) => [r.area, { text: r.text, at: r.at }]));
      const area = dirs.find((d) => notes.has(d) || purposes.has(d));
      if (!area) return { area: dirs.at(-1)!, purpose: null, note: null };
      return { area, purpose: purposes.get(area) ?? null, note: notes.get(area) ?? null };
    },

    close: () => db.close(),
  };
}
