"""Orders service: place and list orders. Orders are stored in DynamoDB (one table shared by the
blue and green copies) and each new order is sent to SQS, where a Lambda writes its receipt to S3.

Customers only ever see their own orders; the admin sees all of them."""
import json
import logging
import os
import time
import uuid
from datetime import datetime, timezone
from functools import lru_cache

import boto3
from flask import Flask, g, jsonify, request

import auth
import db

SERVICE = "orders"
APP_VERSION = os.environ.get("APP_VERSION", "dev")  # baked in at build time (git SHA)
COLOR = os.environ.get("COLOR", "n/a")              # blue / green, set by the ECS task definition
ORDERS_TABLE = os.environ.get("ORDERS_TABLE", "orders")
PRODUCTS_TABLE = os.environ.get("PRODUCTS_TABLE", "products")  # names, prices and stock

MAX_LINES = 20
MAX_QUANTITY = 99

# Demo switch for the rollback demo. When True, GET /api/orders returns 500 while
# /api/orders/health still returns 200, so the deploy and smoke test pass but the canary catches it.
DEMO_BREAK_ORDERS = False

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger(SERVICE)


@lru_cache(maxsize=1)
def sqs_client():
    return boto3.client("sqs")


def publish_order(order):
    """Send the order to SQS if QUEUE_URL is set; otherwise just log it. Returns True if queued."""
    queue_url = os.environ.get("QUEUE_URL")
    if not queue_url:
        log.info("QUEUE_URL not set, not sending order %s to SQS", order["id"])
        return False
    try:
        sqs_client().send_message(QueueUrl=queue_url, MessageBody=json.dumps(order))
        log.info("order %s sent to SQS", order["id"])
        return True
    except Exception:  # keep serving even if the queue is unavailable
        log.exception("failed to send order %s to SQS", order["id"])
        return False


def _is_positive_int(value):
    # bool is a subclass of int in Python, so reject it explicitly
    return isinstance(value, int) and not isinstance(value, bool) and value > 0


def can_see(order):
    return g.user["role"] == "admin" or order["user_id"] == g.user["id"]


def validate(data):
    """Return a list of problems with the request body (empty if it is valid)."""
    items = data.get("items")
    if not isinstance(items, list) or not items:
        return ["items must be a non-empty list"]
    if len(items) > MAX_LINES:
        return [f"an order can have at most {MAX_LINES} different items"]

    errors, seen = [], set()
    for item in items:
        product_id = item.get("product_id") if isinstance(item, dict) else None
        if not isinstance(product_id, str) or not product_id.strip():
            errors.append("every item needs a product_id")
            continue
        if product_id in seen:
            errors.append(f"{product_id} is listed twice")
        seen.add(product_id)
        if not _is_positive_int(item.get("quantity")) or item["quantity"] > MAX_QUANTITY:
            errors.append(f"quantity must be a whole number from 1 to {MAX_QUANTITY}")
    return errors


def stock_problems(lines):
    """Compare the order with the stock right now and explain what is short."""
    problems = []
    for line in lines:
        left = (db.get(PRODUCTS_TABLE, line["product_id"]) or {}).get("stock", 0)
        if left <= 0:
            problems.append(f"{line['name']} is sold out")
        elif left < line["quantity"]:
            problems.append(f"only {left} left of {line['name']}")
    return problems


def save_order_and_take_stock(order):
    """One DynamoDB transaction: every product has enough stock and the order is saved, or nothing
    changes at all. Two customers can therefore never both buy the last one. Returns True if saved."""
    take = [{"Update": {
        "TableName": PRODUCTS_TABLE,
        "Key": {"id": {"S": line["product_id"]}},
        "UpdateExpression": "SET stock = stock - :q",
        "ConditionExpression": "stock >= :q",
        "ExpressionAttributeValues": {":q": {"N": str(line["quantity"])}},
    }} for line in order["items"]]
    save = {"Put": {"TableName": ORDERS_TABLE, "Item": db.to_item(order)}}
    for attempt in range(4):
        try:
            db.client().transact_write_items(TransactItems=[*take, save])
            return True
        except db.client().exceptions.TransactionCanceledException as err:
            reasons = {r.get("Code") for r in err.response.get("CancellationReasons", [])}
            if "TransactionConflict" not in reasons or "ConditionalCheckFailed" in reasons:
                return False  # not enough stock
            time.sleep(0.05 * (attempt + 1))  # someone else was buying the same product: try again
    return False


def create_app():
    app = Flask(__name__)

    @app.after_request
    def say_who_answered(response):
        # Lets the live view tie each status code to the copy that produced it.
        response.headers["X-Served-By"] = f"{COLOR} {APP_VERSION}"
        return response

    @app.get("/api/orders/health")
    def health():
        # Deliberately does not touch DynamoDB: a database blip must not make ECS kill every task.
        return jsonify(status="healthy", service=SERVICE, version=APP_VERSION, color=COLOR)

    @app.get("/api/orders")
    @auth.login_required("customer", "admin")
    def list_orders():
        if DEMO_BREAK_ORDERS:
            return jsonify(error="orders listing is broken (DEMO_BREAK_ORDERS)"), 500
        orders = [o for o in db.list_all(ORDERS_TABLE) if can_see(o)]
        return jsonify(sorted(orders, key=lambda o: o["created_at"], reverse=True))

    @app.post("/api/orders")
    @auth.login_required("customer")
    def create_order():
        data = request.get_json(silent=True)
        if not isinstance(data, dict):
            return jsonify(error="request body must be a JSON object"), 400
        errors = validate(data)
        if errors:
            return jsonify(error="validation failed", details=errors), 400

        # Names and prices come from the catalog, never from the browser, so they can't be faked.
        lines = []
        for item in data["items"]:
            product = db.get(PRODUCTS_TABLE, item["product_id"])
            if product is None:
                errors.append(f"unknown product: {item['product_id'][:50]}")
                continue
            lines.append({
                "product_id": product["id"],
                "name": product["name"],
                "price_cents": product["price_cents"],
                "quantity": item["quantity"],
            })
        if errors:
            return jsonify(error="validation failed", details=errors), 400

        order = {
            "id": uuid.uuid4().hex[:8],
            "user_id": g.user["id"],  # from the signed session, so nobody can order as someone else
            "customer": g.user["name"],
            "items": lines,
            "total_cents": sum(line["price_cents"] * line["quantity"] for line in lines),
            "created_at": datetime.now(timezone.utc).isoformat(),
            "served_by": {"version": APP_VERSION, "color": COLOR},
        }
        if not save_order_and_take_stock(order):
            problems = stock_problems(lines) or ["many people are ordering right now, try again"]
            return jsonify(error="not enough stock", details=problems), 409
        queued = publish_order(order)
        return jsonify({**order, "receipt_queued": queued}), 201

    @app.get("/api/orders/<order_id>")
    @auth.login_required("customer", "admin")
    def get_order(order_id):
        order = db.get(ORDERS_TABLE, order_id)
        if order is None or not can_see(order):  # same answer, so IDs can't be probed
            return jsonify(error="order not found"), 404
        return jsonify(order)

    return app


app = create_app()
log.info("orders service starting: version=%s color=%s sqs=%s", APP_VERSION, COLOR,
         "on" if os.environ.get("QUEUE_URL") else "off")
