CREATE TABLE conversation_summaries (
  conversation_id TEXT PRIMARY KEY,
  title TEXT NOT NULL DEFAULT '',
  preview TEXT NOT NULL DEFAULT '',
  step_count INTEGER NOT NULL DEFAULT 0,
  last_modified_time TEXT NOT NULL,
  workspace_uris TEXT NOT NULL,
  parent_conversation_id TEXT NOT NULL DEFAULT ''
);
