"""Products service: the shop catalog and its stock. The rows are loaded from catalog.json when the
table is created (by Terraform on AWS, by local/aws_local.py on a laptop). Only the admin can change
the stock; placing an order takes stock too (see the orders service)."""
import logging
import os

from flask import Flask, jsonify, request

import auth
import db

SERVICE = "products"
APP_VERSION = os.environ.get("APP_VERSION", "dev")  # baked in at build time (git SHA)
COLOR = os.environ.get("COLOR", "n/a")
PRODUCTS_TABLE = os.environ.get("PRODUCTS_TABLE", "products")
MAX_STOCK = 9999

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

    @app.patch("/api/products/<product_id>")
    @auth.login_required("admin")
    def set_stock(product_id):
        data = request.get_json(silent=True)
        stock = data.get("stock") if isinstance(data, dict) else None
        # bool is a subclass of int in Python, so reject it explicitly
        if isinstance(stock, bool) or not isinstance(stock, int) or not 0 <= stock <= MAX_STOCK:
            return jsonify(error=f"stock must be a whole number from 0 to {MAX_STOCK}"), 400
        try:
            db.client().update_item(
                TableName=PRODUCTS_TABLE,
                Key={"id": {"S": product_id}},
                UpdateExpression="SET stock = :s",
                ConditionExpression="attribute_exists(id)",
                ExpressionAttributeValues={":s": {"N": str(stock)}},
            )
        except db.client().exceptions.ConditionalCheckFailedException:
            return jsonify(error="product not found"), 404
        return jsonify(db.get(PRODUCTS_TABLE, product_id))

    return app


app = create_app()
