-- UI snapshots only. Message history and delivery state stay in the Go core.
CREATE TABLE frontend_cache (
    scope TEXT NOT NULL,
    key TEXT NOT NULL,
    value TEXT NOT NULL,
    PRIMARY KEY (scope, key)
);
