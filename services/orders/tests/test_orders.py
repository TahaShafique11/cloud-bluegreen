import json

import pytest

import app as orders_module
from app import create_app

VALID = {"user_id": "u1", "item": "book", "quantity": 2}


@pytest.fixture
def client(monkeypatch):
    monkeypatch.delenv("QUEUE_URL", raising=False)
    return create_app().test_client()


def test_health(client):
    resp = client.get("/api/orders/health")
    assert resp.status_code == 200
    body = resp.get_json()
    assert body["status"] == "healthy"
    assert body["service"] == "orders"
    assert "version" in body and "color" in body


def test_create_and_list_order(client):
    resp = client.post("/api/orders", json=VALID)
    assert resp.status_code == 201
    order = resp.get_json()
    assert order["item"] == "book" and order["quantity"] == 2
    assert order["receipt_queued"] is False  # no QUEUE_URL locally

    listed = client.get("/api/orders").get_json()
    assert [o["id"] for o in listed] == [order["id"]]
    assert client.get(f"/api/orders/{order['id']}").status_code == 200


@pytest.mark.parametrize(
    "change",
    [
        {"user_id": ""},
        {"item": None},
        {"quantity": 0},
        {"quantity": -3},
        {"quantity": "2"},
        {"quantity": True},
    ],
)
def test_create_order_validation(client, change):
    resp = client.post("/api/orders", json={**VALID, **change})
    assert resp.status_code == 400
    assert resp.get_json()["error"] == "validation failed"


def test_order_sent_to_sqs_when_queue_url_set(client, monkeypatch):
    sent = []

    class FakeSQS:
        def send_message(self, QueueUrl, MessageBody):
            sent.append((QueueUrl, json.loads(MessageBody)))

    monkeypatch.setenv("QUEUE_URL", "https://sqs.example/queue")
    monkeypatch.setattr(orders_module, "_get_sqs_client", lambda: FakeSQS())

    resp = client.post("/api/orders", json=VALID)
    assert resp.status_code == 201
    assert resp.get_json()["receipt_queued"] is True
    assert sent[0][0] == "https://sqs.example/queue"
    assert sent[0][1]["item"] == "book"


def test_demo_break_returns_500_but_health_ok(client, monkeypatch):
    monkeypatch.setattr(orders_module, "DEMO_BREAK_ORDERS", True)
    assert client.get("/api/orders").status_code == 500
    assert client.get("/api/orders/health").status_code == 200
