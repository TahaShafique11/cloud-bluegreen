import json

import pytest
from moto import mock_aws

import app as receipts_module
from app import BUCKET_NAME, create_app

RECEIPT = {"receipt_for_order": "8ad6140d", "total_cents": 1200}


@pytest.fixture
def client():
    with mock_aws():  # an in-process fake AWS, so the real S3 code is what gets tested
        receipts_module.s3_client.cache_clear()
        s3 = receipts_module.s3_client()
        s3.create_bucket(Bucket=BUCKET_NAME)
        s3.put_object(Bucket=BUCKET_NAME, Key="receipts/8ad6140d.json", Body=json.dumps(RECEIPT))
        s3.put_object(Bucket=BUCKET_NAME, Key="secret.json", Body="{}")
        yield create_app().test_client()


def test_health(client):
    body = client.get("/api/receipts/health").get_json()
    assert body["status"] == "healthy" and body["service"] == "receipts"


def test_get_receipt(client):
    assert client.get("/api/receipts/8ad6140d").get_json() == RECEIPT


def test_receipt_not_written_yet_404(client):
    resp = client.get("/api/receipts/00000000")
    assert resp.status_code == 404
    assert resp.get_json()["error"] == "no receipt yet"


@pytest.mark.parametrize("bad_id", ["..%2Fsecret", "8AD6140D", "8ad6140", "8ad6140d.json", "8ad6140d%0A"])
def test_only_order_ids_are_accepted(client, bad_id):
    assert client.get(f"/api/receipts/{bad_id}").status_code in (400, 404)
    assert client.get(f"/api/receipts/{bad_id}").get_json() != {}
