CREATE TABLE frontend_metadata (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL
);

CREATE TABLE sticker_categories (
    id INTEGER PRIMARY KEY,
    name TEXT NOT NULL UNIQUE CHECK (length(trim(name)) > 0),
    position INTEGER NOT NULL UNIQUE
);

CREATE TABLE stickers (
    id INTEGER PRIMARY KEY,
    category_id INTEGER NOT NULL
        REFERENCES sticker_categories(id) ON DELETE CASCADE,
    text TEXT NOT NULL CHECK (length(trim(text)) > 0),
    position INTEGER NOT NULL,
    UNIQUE (category_id, position)
);
