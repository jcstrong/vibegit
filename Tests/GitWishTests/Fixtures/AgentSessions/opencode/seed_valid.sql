CREATE TABLE session_v2 (
  id TEXT PRIMARY KEY,
  directory TEXT NOT NULL,
  title TEXT,
  slug TEXT,
  parent_id TEXT,
  time_archived INTEGER,
  time_updated INTEGER NOT NULL
);
