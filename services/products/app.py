"""Products service: the shop catalog. Read-only; the rows are loaded from catalog.json when the
table is created (by Terraform on AWS, by local/aws_local.py on a laptop)."""
import logging
import os

from flask import Flask, jsonify

import db

SERVICE = "products"
APP_VERSION = os.environ.get("APP_VERSION", "dev")  # baked in at build time (git SHA)
COLOR = os.environ.get("COLOR", "n/a")
PRODUCTS_TABLE = os.environ.get("PRODUCTS_TABLE", "products")

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")


def create_app():
    app = Flask(__name__)

    @app.get("/api/products/health")
    def health():
        return jsonify(status="healthy", service=SERVICE, version=APP_VERSION, color=COLOR)

    @app.get("/api/products")
    def list_products():
        return jsonify(sorted(db.list_all(PRODUCTS_TABLE), key=lambda p: p["name"]))

    @app.get("/api/products/<product_id>")
    def get_product(product_id):
        product = db.get(PRODUCTS_TABLE, product_id)
        if product is None:
            return jsonify(error="product not found"), 404
        return jsonify(product)

    return app


app = create_app()
