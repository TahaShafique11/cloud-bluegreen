"""Frontend service: one page that talks to the users and orders APIs via same-origin URLs."""
import os

from flask import Flask, jsonify, render_template

SERVICE = "frontend"
APP_VERSION = os.environ.get("APP_VERSION", "dev")  # baked in at build time (git SHA)
COLOR = os.environ.get("COLOR", "n/a")


def create_app():
    app = Flask(__name__)

    @app.get("/health")
    def health():
        return jsonify(status="healthy", service=SERVICE, version=APP_VERSION, color=COLOR)

    @app.get("/")
    def index():
        return render_template("index.html", version=APP_VERSION)

    return app


app = create_app()
