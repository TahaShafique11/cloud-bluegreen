"""Small DynamoDB helper. The same file is used by users, orders and products: each service has
its own image, so each carries its own copy.

Every table has one string key, "id". Credentials come from the ECS task role; locally,
AWS_ENDPOINT_URL points boto3 at an emulator, so the code path is the same everywhere.
"""
from decimal import Decimal
from functools import lru_cache

import boto3
from boto3.dynamodb.types import TypeDeserializer, TypeSerializer

_serialize = TypeSerializer().serialize
_deserialize = TypeDeserializer().deserialize


@lru_cache(maxsize=1)
def client():
    return boto3.client("dynamodb")  # clients are thread-safe (boto3 resources are not)


def _plain(value):
    """DynamoDB returns numbers as Decimal; we only store whole numbers, so turn them into int."""
    if isinstance(value, Decimal):
        return int(value)
    if isinstance(value, list):
        return [_plain(v) for v in value]
    if isinstance(value, dict):
        return {k: _plain(v) for k, v in value.items()}
    return value


def _from_item(item):
    return {k: _plain(_deserialize(v)) for k, v in item.items()}


def to_item(record):
    return {k: _serialize(v) for k, v in record.items()}


def put(table, record):
    client().put_item(TableName=table, Item=to_item(record))


def get(table, record_id):
    item = client().get_item(TableName=table, Key={"id": {"S": record_id}}, ConsistentRead=True).get("Item")
    return _from_item(item) if item else None


def list_all(table):
    """Scan the whole table. Fine for a demo; a big table would need a query on an index."""
    pages = client().get_paginator("scan").paginate(TableName=table, ConsistentRead=True)
    return [_from_item(item) for page in pages for item in page["Items"]]
