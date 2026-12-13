"""Orders service: place and list orders; each new order is sent to SQS for a durable receipt."""
import json
import logging
import os
import threading
import uuid
from datetime import datetime, timezone

from flask import Flask, jsonify, request

SERVICE = "orders"
APP_VERSION = os.environ.get("APP_VERSION", "dev")  # baked in at build time (git SHA)
COLOR = os.environ.get("COLOR", "n/a")              # blue / green, set by the ECS task definition

# Demo switch for the rollback demo. When True, GET /api/orders returns 500 while
# /api/orders/health still returns 200, so the deploy and smoke test pass but the canary catches it.
DEMO_BREAK_ORDERS = False

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger(SERVICE)

_sqs_client = None


def _get_sqs_client():
    global _sqs_client
    if _sqs_client is None:
        import boto3  # imported lazily: only needed in the cloud

        _sqs_client = boto3.client("sqs")
    return _sqs_client


def publish_order(order):
    """Send the order to SQS if QUEUE_URL is set; otherwise just log it. Returns True if queued."""
    queue_url = os.environ.get("QUEUE_URL")
    if not queue_url:
        log.info("QUEUE_URL not set, not sending order %s to SQS (local mode)", order["id"])
        return False
    try:
        _get_sqs_client().send_message(QueueUrl=queue_url, MessageBody=json.dumps(order))
        log.info("order %s sent to SQS", order["id"])
        return True
    except Exception:  # keep serving even if the queue is unavailable
        log.exception("failed to send order %s to SQS", order["id"])
        return False


def create_app():
    app = Flask(__name__)
    orders = {}
    lock = threading.Lock()

    @app.get("/api/orders/health")
    def health():
        return jsonify(status="healthy", service=SERVICE, version=APP_VERSION, color=COLOR)

    @app.get("/api/orders")
    def list_orders():
        if DEMO_BREAK_ORDERS:
            return jsonify(error="orders listing is broken (DEMO_BREAK_ORDERS)"), 500
        with lock:
            return jsonify(list(orders.values()))

    @app.post("/api/orders")
    def create_order():
        data = request.get_json(silent=True)
        if not isinstance(data, dict):
            return jsonify(error="request body must be a JSON object"), 400

        user_id = data.get("user_id")
        item = data.get("item")
        quantity = data.get("quantity")
        errors = []
        if not isinstance(user_id, str) or not user_id.strip():
            errors.append("user_id is required")
        if not isinstance(item, str) or not item.strip():
            errors.append("item is required")
        elif len(item.strip()) > 100:
            errors.append("item must be at most 100 characters")
        # bool is a subclass of int in Python, so reject it explicitly
        if isinstance(quantity, bool) or not isinstance(quantity, int) or quantity <= 0:
            errors.append("quantity must be an integer greater than 0")
        if errors:
            return jsonify(error="validation failed", details=errors), 400

        order = {
            "id": uuid.uuid4().hex[:8],
            "user_id": user_id.strip(),
            "item": item.strip(),
            "quantity": quantity,
            "created_at": datetime.now(timezone.utc).isoformat(),
            "served_by": {"version": APP_VERSION, "color": COLOR},
        }
        with lock:
            orders[order["id"]] = order
        queued = publish_order(order)
        return jsonify({**order, "receipt_queued": queued}), 201

    @app.get("/api/orders/<order_id>")
    def get_order(order_id):
        with lock:
            order = orders.get(order_id)
        if order is None:
            return jsonify(error="order not found"), 404
        return jsonify(order)

    return app


app = create_app()
log.info("orders service starting: version=%s color=%s sqs=%s", APP_VERSION, COLOR,
         "on" if os.environ.get("QUEUE_URL") else "off")
