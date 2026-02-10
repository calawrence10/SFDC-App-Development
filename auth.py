"""
Lórien - Authentication
Handles user registration, login, sessions, and middleware.
"""

import hashlib
import os
import uuid
from datetime import datetime, timedelta, timezone

from database import query_one, execute, query_all
from framework import redirect


def hash_password(password):
    """Hash a password using PBKDF2-SHA256 with a random salt."""
    salt = os.urandom(32)
    key = hashlib.pbkdf2_hmac('sha256', password.encode('utf-8'), salt, 100000)
    return salt.hex() + ':' + key.hex()


def verify_password(password, stored_hash):
    """Verify a password against a stored hash."""
    try:
        salt_hex, key_hex = stored_hash.split(':')
        salt = bytes.fromhex(salt_hex)
        stored_key = bytes.fromhex(key_hex)
        new_key = hashlib.pbkdf2_hmac('sha256', password.encode('utf-8'), salt, 100000)
        return new_key == stored_key
    except (ValueError, AttributeError):
        return False


def create_user(email, password, name):
    """Create a new user. Returns user dict or None if email exists."""
    existing = query_one("SELECT id FROM users WHERE email = ?", [email.lower()])
    if existing:
        return None

    user_id = str(uuid.uuid4())
    password_hash = hash_password(password)
    execute(
        "INSERT INTO users (id, email, password_hash, name) VALUES (?, ?, ?, ?)",
        [user_id, email.lower(), password_hash, name]
    )
    return {'id': user_id, 'email': email.lower(), 'name': name}


def authenticate(email, password):
    """Authenticate a user. Returns user dict or None."""
    user = query_one(
        "SELECT id, email, password_hash, name FROM users WHERE email = ?",
        [email.lower()]
    )
    if user and verify_password(password, user['password_hash']):
        return {'id': user['id'], 'email': user['email'], 'name': user['name']}
    return None


def create_session(user_id):
    """Create a new session for a user. Returns session ID."""
    session_id = str(uuid.uuid4())
    expires_at = datetime.now(timezone.utc) + timedelta(days=30)
    execute(
        "INSERT INTO sessions (id, user_id, expires_at) VALUES (?, ?, ?)",
        [session_id, user_id, expires_at.isoformat()]
    )
    return session_id


def get_session_user(session_id):
    """Get the user for a session. Returns user dict or None."""
    if not session_id:
        return None

    row = query_one("""
        SELECT u.id, u.email, u.name, s.expires_at
        FROM sessions s
        JOIN users u ON u.id = s.user_id
        WHERE s.id = ?
    """, [session_id])

    if not row:
        return None

    try:
        expires = datetime.fromisoformat(row['expires_at'])
        if expires.tzinfo is None:
            expires = expires.replace(tzinfo=timezone.utc)
        if expires < datetime.now(timezone.utc):
            execute("DELETE FROM sessions WHERE id = ?", [session_id])
            return None
    except (ValueError, TypeError):
        return None

    return {'id': row['id'], 'email': row['email'], 'name': row['name']}


def destroy_session(session_id):
    """Delete a session."""
    if session_id:
        execute("DELETE FROM sessions WHERE id = ?", [session_id])


# Routes that don't require authentication
PUBLIC_PATHS = {'/', '/login', '/register', '/static'}


def auth_middleware(request):
    """Middleware that loads user from session and protects private routes."""
    session_id = request.cookies.get('session_id')
    if session_id:
        request.user = get_session_user(session_id)
        request.session_id = session_id

    if request.path.startswith('/static/'):
        return None

    if request.path in PUBLIC_PATHS:
        return None

    if request.user is None:
        return redirect('/login')

    return None
