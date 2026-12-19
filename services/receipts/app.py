"""Receipts service: reads the receipt files that the notify Lambda writes to S3. It can only read
them; the Lambda can only write them. Customers get their own receipts only."""
import json
import logging
import os
import re
from functools import lru_cache

import boto3
from botocore.exceptions import ClientError
from flask import Flask, g, jsonify

import auth

SERVICE = "receipts"
APP_VERSION = os.environ.get("APP_VERSION", "dev")  # baked in at build time (git SHA)
COLOR = os.environ.get("COLOR", "n/a")
BUCKET_NAME = os.environ.get("BUCKET_NAME", "receipts")

# Order IDs are 8 hex characters. Anything else is rejected before it becomes part of an S3 key.
ORDER_ID = re.compile(r"[0-9a-f]{8}")

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")


@lru_cache(maxsize=1)
def s3_client():
    return boto3.client("s3")


def create_app():
    app = Flask(__name__)

    @app.get("/api/receipts/health")
    def health():
        return jsonify(status="healthy", service=SERVICE, version=APP_VERSION, color=COLOR)

    @app.get("/api/receipts/<order_id>")
    @auth.login_required("customer", "admin")
    def get_receipt(order_id):
        if not ORDER_ID.fullmatch(order_id):
            return jsonify(error="not a valid order ID"), 400
        try:
            obj = s3_client().get_object(Bucket=BUCKET_NAME, Key=f"receipts/{order_id}.json")
        except ClientError as err:
            if err.response["Error"]["Code"] == "NoSuchKey":
                return jsonify(error="no receipt yet"), 404
            raise
        receipt = json.loads(obj["Body"].read())
        if g.user["role"] != "admin" and receipt["user_id"] != g.user["id"]:
            return jsonify(error="no receipt yet"), 404  # same answer, so IDs can't be probed
        return jsonify(receipt)

    return app


app = create_app()
