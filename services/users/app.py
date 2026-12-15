"""Users service: customer accounts and login. Accounts are stored in DynamoDB.

There is one admin. Its username and password come from the environment (a private .env file
locally, an encrypted SSM parameter on AWS), never from the code: the repository is public.
"""
import hashlib
import hmac
import logging
import os

from flask import Flask, jsonify, request
from werkzeug.security import check_password_hash, generate_password_hash

import auth
import db

SERVICE = "users"
APP_VERSION = os.environ.get("APP_VERSION", "dev")  # baked in at build time (git SHA)
COLOR = os.environ.get("COLOR", "n/a")              # set by the ECS task definition
USERS_TABLE = os.environ.get("USERS_TABLE", "users")

# Checked when the email is unknown, so a wrong email takes as long as a wrong password.
NO_SUCH_USER = generate_password_hash("no such user")

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger(SERVICE)


def user_id_for(email):
    """The ID is derived from the email: login needs no extra index, and an email can't sign up twice."""
    return hashlib.sha256(email.encode()).hexdigest()[:16]


def is_admin(username, password):
    expected_name = os.environ.get("ADMIN_USERNAME", "")
    expected_password = os.environ.get("ADMIN_PASSWORD", "")
    if not expected_name or not expected_password:
        return False  # not configured: admin login is off
    name_ok = hmac.compare_digest(username.encode(), expected_name.encode())
    password_ok = hmac.compare_digest(password.encode(), expected_password.encode())
    return name_ok and password_ok


def body_fields(*names):
    """The named text fields of the JSON body; anything missing or not text becomes ""."""
    data = request.get_json(silent=True)
    data = data if isinstance(data, dict) else {}
    return [data[n] if isinstance(data.get(n), str) else "" for n in names]


def create_app():
    app = Flask(__name__)

    @app.get("/api/users/health")
    def health():
        return jsonify(status="healthy", service=SERVICE, version=APP_VERSION, color=COLOR)

    @app.get("/api/users/me")
    def me():
        return jsonify(user=auth.current_user())

    @app.post("/api/users/signup")
    def signup():
        name, email, password = body_fields("name", "email", "password")
        name, email = name.strip(), email.strip().lower()
        errors = []
        if not 1 <= len(name) <= 100:
            errors.append("enter a name of up to 100 characters")
        if "@" not in email or len(email) > 254:
            errors.append("enter a valid email")
        if not 8 <= len(password) <= 128:
            errors.append("the password needs 8 to 128 characters")
        if errors:
            return jsonify(error="validation failed", details=errors), 400

        user = {"id": user_id_for(email), "name": name, "email": email,
                "password_hash": generate_password_hash(password)}
        try:
            db.client().put_item(TableName=USERS_TABLE, Item=db.to_item(user),
                                 ConditionExpression="attribute_not_exists(id)")
        except db.client().exceptions.ConditionalCheckFailedException:
            return jsonify(error="this email already has an account"), 409
        log.info("created user %s", user["id"])
        response = jsonify(id=user["id"], name=name, role="customer")
        return auth.start_session(response, user["id"], name, "customer"), 201

    @app.post("/api/users/login")
    def login():
        email, password = body_fields("email", "password")
        user = db.get(USERS_TABLE, user_id_for(email.strip().lower()))
        password_ok = check_password_hash(user["password_hash"] if user else NO_SUCH_USER, password[:128])
        if not user or not password_ok:
            return jsonify(error="wrong email or password"), 401
        response = jsonify(id=user["id"], name=user["name"], role="customer")
        return auth.start_session(response, user["id"], user["name"], "customer")

    @app.post("/api/users/admin-login")
    def admin_login():
        username, password = body_fields("username", "password")
        if not is_admin(username, password):
            log.warning("failed admin login")
            return jsonify(error="wrong username or password"), 401
        return auth.start_session(jsonify(id="admin", name="Admin", role="admin"), "admin", "Admin", "admin")

    @app.post("/api/users/logout")
    def logout():
        response = jsonify(user=None)
        response.delete_cookie(auth.COOKIE, httponly=True, samesite="Strict")
        return response

    @app.get("/api/users")
    @auth.login_required("admin")
    def list_users():
        users = sorted(db.list_all(USERS_TABLE), key=lambda u: u["name"].lower())
        return jsonify([{"id": u["id"], "name": u["name"], "email": u["email"]} for u in users])  # no hashes

    return app


app = create_app()
