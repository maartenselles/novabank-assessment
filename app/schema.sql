-- Application schema. Used by the app at start-up where it may create tables (local SQLite,
-- dev while the app identity is still database admin) and by the database admin group
-- otherwise (scripts/db/app-role.sql). Must stay valid for both PostgreSQL and SQLite.
CREATE TABLE IF NOT EXISTS customers (
    id          TEXT PRIMARY KEY,
    name        TEXT NOT NULL,
    email       TEXT NOT NULL,
    created_at  TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);
