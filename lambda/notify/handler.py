"""Notify Lambda: turns each order message from SQS into a receipt JSON file in S3.

Triggered by an SQS event source mapping. Uses partial batch responses, so only the
messages that failed are retried (and moved to the DLQ after 3 attempts).
"""
import json
import logging
import os
from datetime import datetime, timezone

import boto3  # included in the Lambda Python runtime

log = logging.getLogger()
log.setLevel(logging.INFO)

s3 = boto3.client("s3")
BUCKET_NAME = os.environ["BUCKET_NAME"]


def build_receipt(order):
    return {
        "receipt_for_order": order["id"],
        "user_id": order["user_id"],
        "customer": order["customer"],
        "items": order["items"],
        "total_cents": order["total_cents"],
        "ordered_at": order.get("created_at"),
        "served_by": order.get("served_by"),
        "receipt_created_at": datetime.now(timezone.utc).isoformat(),
    }


def handler(event, context):
    failures = []
    for record in event.get("Records", []):
        try:
            order = json.loads(record["body"])
            key = f"receipts/{order['id']}.json"
            s3.put_object(
                Bucket=BUCKET_NAME,
                Key=key,
                Body=json.dumps(build_receipt(order), indent=2).encode(),
                ContentType="application/json",
            )
            log.info("wrote s3://%s/%s", BUCKET_NAME, key)
        except Exception:
            log.exception("failed to process message %s", record.get("messageId"))
            failures.append({"itemIdentifier": record["messageId"]})
    return {"batchItemFailures": failures}
