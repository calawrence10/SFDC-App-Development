"""
Lórien - Database Layer
SQLite database initialization and helper functions.
"""

import sqlite3
import os

DB_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'lorien.db')

SCHEMA = """
-- Users
CREATE TABLE IF NOT EXISTS users (
    id TEXT PRIMARY KEY,
    email TEXT UNIQUE NOT NULL,
    password_hash TEXT NOT NULL,
    name TEXT NOT NULL,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

-- Sessions
CREATE TABLE IF NOT EXISTS sessions (
    id TEXT PRIMARY KEY,
    user_id TEXT NOT NULL,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    expires_at TIMESTAMP NOT NULL,
    FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
);

-- Homes
CREATE TABLE IF NOT EXISTS homes (
    id TEXT PRIMARY KEY,
    user_id TEXT NOT NULL,
    name TEXT NOT NULL DEFAULT 'My Home',
    home_type TEXT DEFAULT 'single_family',
    year_built INTEGER,
    square_footage INTEGER,
    bedrooms INTEGER,
    bathrooms REAL,
    address TEXT,
    notes TEXT,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
);

-- Appliances
CREATE TABLE IF NOT EXISTS appliances (
    id TEXT PRIMARY KEY,
    home_id TEXT NOT NULL,
    name TEXT NOT NULL,
    category TEXT NOT NULL,
    brand TEXT,
    model TEXT,
    year_installed INTEGER,
    location TEXT,
    notes TEXT,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (home_id) REFERENCES homes(id) ON DELETE CASCADE
);

-- Maintenance Tasks
CREATE TABLE IF NOT EXISTS maintenance_tasks (
    id TEXT PRIMARY KEY,
    home_id TEXT NOT NULL,
    appliance_id TEXT,
    title TEXT NOT NULL,
    description TEXT,
    frequency_days INTEGER NOT NULL,
    category TEXT,
    priority TEXT DEFAULT 'medium',
    purchase_url TEXT,
    purchase_item TEXT,
    is_custom INTEGER DEFAULT 0,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (home_id) REFERENCES homes(id) ON DELETE CASCADE,
    FOREIGN KEY (appliance_id) REFERENCES appliances(id) ON DELETE SET NULL
);

-- Task Completions
CREATE TABLE IF NOT EXISTS task_completions (
    id TEXT PRIMARY KEY,
    task_id TEXT NOT NULL,
    completed_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    notes TEXT,
    cost REAL,
    FOREIGN KEY (task_id) REFERENCES maintenance_tasks(id) ON DELETE CASCADE
);

-- Vendors
CREATE TABLE IF NOT EXISTS vendors (
    id TEXT PRIMARY KEY,
    home_id TEXT NOT NULL,
    name TEXT NOT NULL,
    category TEXT NOT NULL,
    phone TEXT,
    email TEXT,
    website TEXT,
    address TEXT,
    rating INTEGER DEFAULT 0,
    notes TEXT,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (home_id) REFERENCES homes(id) ON DELETE CASCADE
);
"""


def get_db():
    """Get a database connection with row factory."""
    conn = sqlite3.connect(DB_PATH)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA foreign_keys = ON")
    conn.execute("PRAGMA journal_mode = WAL")
    return conn


def init_db():
    """Initialize the database schema."""
    conn = get_db()
    conn.executescript(SCHEMA)
    conn.commit()
    conn.close()
    print("  Database initialized.")


def query_one(sql, params=None):
    """Execute a query and return one row as a dict."""
    conn = get_db()
    cursor = conn.execute(sql, params or [])
    row = cursor.fetchone()
    conn.close()
    return dict(row) if row else None


def query_all(sql, params=None):
    """Execute a query and return all rows as dicts."""
    conn = get_db()
    cursor = conn.execute(sql, params or [])
    rows = [dict(row) for row in cursor.fetchall()]
    conn.close()
    return rows


def execute(sql, params=None):
    """Execute a write query (INSERT, UPDATE, DELETE)."""
    conn = get_db()
    cursor = conn.execute(sql, params or [])
    conn.commit()
    last_id = cursor.lastrowid
    conn.close()
    return last_id


def execute_many(sql, param_list):
    """Execute a write query with multiple parameter sets."""
    conn = get_db()
    conn.executemany(sql, param_list)
    conn.commit()
    conn.close()
