import Foundation

let agoraSchemaVersion = 1

let agoraSchemaV1 = """
CREATE TABLE IF NOT EXISTS series (
  id TEXT PRIMARY KEY, name TEXT NOT NULL UNIQUE, colour TEXT NOT NULL, description TEXT NOT NULL DEFAULT '',
  archived INTEGER NOT NULL, created_at REAL NOT NULL);
CREATE TABLE IF NOT EXISTS reels (
  id TEXT PRIMARY KEY, title TEXT NOT NULL, note TEXT, series TEXT, stage TEXT NOT NULL, queue_order REAL NOT NULL,
  post_day TEXT, film_day TEXT, edit_day TEXT, filmed_at REAL, edited_at REAL, posted_at REAL, link TEXT,
  created_at REAL NOT NULL, updated_at REAL NOT NULL,
  review_day TEXT, approved_at REAL, draft_state TEXT NOT NULL DEFAULT 'none', shape TEXT NOT NULL DEFAULT 'hook-points');
CREATE TABLE IF NOT EXISTS scripts (
  id TEXT PRIMARY KEY, reel_id TEXT NOT NULL, version INTEGER NOT NULL, hook TEXT NOT NULL, points TEXT NOT NULL,
  full_text TEXT, note TEXT, source TEXT NOT NULL, created_at REAL NOT NULL);
CREATE TABLE IF NOT EXISTS leads (
  id TEXT PRIMARY KEY, name TEXT NOT NULL, platform TEXT NOT NULL, need TEXT, stage TEXT NOT NULL, follow_up_day TEXT,
  follow_up_note TEXT, reel_id TEXT, created_at REAL NOT NULL, updated_at REAL NOT NULL, closed_at REAL);
CREATE TABLE IF NOT EXISTS lead_log (
  id TEXT PRIMARY KEY, lead_id TEXT NOT NULL, at REAL NOT NULL, text TEXT NOT NULL, kind TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT);
CREATE INDEX IF NOT EXISTS reels_stage ON reels(stage, queue_order);
CREATE INDEX IF NOT EXISTS scripts_reel ON scripts(reel_id, version);
CREATE INDEX IF NOT EXISTS leads_follow_up ON leads(follow_up_day);
CREATE INDEX IF NOT EXISTS lead_log_lead ON lead_log(lead_id, at);
"""

func agoraDatabaseURL(home: URL) -> URL {
    home.appendingPathComponent("Library/Application Support/Agora/agora.sqlite")
}
