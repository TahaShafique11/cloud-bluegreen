"""Login sessions. The same file is used by users, orders, products and receipts.

The users service checks the password and puts a signed cookie in the browser. The other services
only verify the signature, so they know who is asking without calling the users service, and it
makes no difference whether blue or green answers. The key comes from the environment; a service
without one refuses to start rather than running with a guessable default.
"""
import hashlib
import os
from functools import wraps

from flask import g, jsonify, request
from itsdangerous import BadSignature, URLSafeTimedSerializer

COOKIE = "session"
MAX_AGE = 8 * 60 * 60  # seconds: log in again after a working day

_secret = os.environ["SESSION_SECRET"]
if len(_secret) < 32:
    raise RuntimeError("SESSION_SECRET must be at least 32 characters")
_serializer = URLSafeTimedSerializer(_secret, salt="session", signer_kwargs={"digest_method": hashlib.sha256})


def make_token(user_id, name, role):
    return _serializer.dumps({"id": user_id, "name": name, "role": role})


def start_session(response, user_id, name, role):
    # HttpOnly: page scripts can't read it. SameSite=Strict: other sites can't send requests with it.
    # Not Secure, because the demo load balancer has no HTTPS. Production must set secure=True.
    response.set_cookie(COOKIE, make_token(user_id, name, role), max_age=MAX_AGE, httponly=True, samesite="Strict")
    return response


def current_user():
    """The logged-in user as {"id", "name", "role"}, or None."""
    try:
        return _serializer.loads(request.cookies.get(COOKIE, ""), max_age=MAX_AGE)
    except BadSignature:  # missing, changed or expired
        return None


def login_required(*roles):
    """Only let these roles in: 401 if nobody is logged in, 403 if it's the wrong kind of user."""
    def decorator(view):
        @wraps(view)
        def wrapper(*args, **kwargs):
            g.user = current_user()
            if g.user is None:
                return jsonify(error="log in first"), 401
            if g.user["role"] not in roles:
                return jsonify(error="you don't have access to this"), 403
            return view(*args, **kwargs)
        return wrapper
    return decorator
