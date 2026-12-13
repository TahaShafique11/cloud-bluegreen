"""Users service: create and list users (in-memory demo storage)."""
import logging
import os
import threading
import uuid

from flask import Flask, jsonify, request

SERVICE = "users"
APP_VERSION = os.environ.get("APP_VERSION", "dev")  # baked in at build time (git SHA)
COLOR = os.environ.get("COLOR", "n/a")              # set by the ECS task definition

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger(SERVICE)


def create_app():
    app = Flask(__name__)
    users = {}
    lock = threading.Lock()

    @app.get("/api/users/health")
    def health():
        return jsonify(status="healthy", service=SERVICE, version=APP_VERSION, color=COLOR)

    @app.get("/api/users")
    def list_users():
        with lock:
            return jsonify(list(users.values()))

    @app.post("/api/users")
    def create_user():
        data = request.get_json(silent=True)
        if not isinstance(data, dict):
            return jsonify(error="request body must be a JSON object"), 400

        name = data.get("name")
        email = data.get("email")
        errors = []
        if not isinstance(name, str) or not name.strip():
            errors.append("name is required")
        elif len(name.strip()) > 100:
            errors.append("name must be at most 100 characters")
        if not isinstance(email, str) or "@" not in email or len(email) > 254:
            errors.append("a valid email is required")
        if errors:
            return jsonify(error="validation failed", details=errors), 400

        user = {"id": uuid.uuid4().hex[:8], "name": name.strip(), "email": email.strip()}
        with lock:
            users[user["id"]] = user
        log.info("created user %s", user["id"])
        return jsonify(user), 201

    @app.get("/api/users/<user_id>")
    def get_user(user_id):
        with lock:
            user = users.get(user_id)
        if user is None:
            return jsonify(error="user not found"), 404
        return jsonify(user)

    return app


app = create_app()
