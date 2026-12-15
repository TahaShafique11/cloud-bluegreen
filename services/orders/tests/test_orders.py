import json

import boto3
import pytest
from moto import mock_aws

import app as orders_module
import auth
import db
from app import ORDERS_TABLE, PRODUCTS_TABLE, create_app

MUG = {"id": "mug", "name": "Coffee mug", "price_cents": 1200, "stock": 10}
CAP = {"id": "cap", "name": "Canvas cap", "price_cents": 1500, "stock": 5}
VALID = {"items": [{"product_id": "mug", "quantity": 2}, {"product_id": "cap", "quantity": 1}]}


def browser(app, user_id, name="Test", role="customer"):
    """A client that is already logged in."""
    client = app.test_client()
    client.set_cookie(auth.COOKIE, auth.make_token(user_id, name, role))
    return client


def stock(product_id):
    return db.get(PRODUCTS_TABLE, product_id)["stock"]


@pytest.fixture
def app(monkeypatch):
    monkeypatch.delenv("QUEUE_URL", raising=False)
    with mock_aws():  # an in-process fake AWS, so the real DynamoDB and SQS code is what gets tested
        db.client.cache_clear()
        orders_module.sqs_client.cache_clear()
        for table in (ORDERS_TABLE, PRODUCTS_TABLE):
            db.client().create_table(
                TableName=table,
                KeySchema=[{"AttributeName": "id", "KeyType": "HASH"}],
                AttributeDefinitions=[{"AttributeName": "id", "AttributeType": "S"}],
                BillingMode="PAY_PER_REQUEST",
            )
        db.put(PRODUCTS_TABLE, MUG)
        db.put(PRODUCTS_TABLE, CAP)
        yield create_app()


@pytest.fixture
def client(app):
    return browser(app, "u1", "Ali")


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
    assert order["total_cents"] == 2 * 1200 + 1500
    assert order["items"][0] == {"product_id": "mug", "name": "Coffee mug", "price_cents": 1200, "quantity": 2}
    assert order["user_id"] == "u1" and order["customer"] == "Ali"
    assert order["receipt_queued"] is False  # no QUEUE_URL in this test

    listed = client.get("/api/orders")
    assert listed.status_code == 200
    assert [o["id"] for o in listed.get_json()] == [order["id"]]
    assert client.get(f"/api/orders/{order['id']}").get_json()["total_cents"] == order["total_cents"]


def test_newest_order_first(client):
    ids = [client.post("/api/orders", json=VALID).get_json()["id"] for _ in range(3)]
    assert [o["id"] for o in client.get("/api/orders").get_json()] == ids[::-1]


def test_price_comes_from_the_catalog_not_the_browser(client):
    cheat = {"items": [{"product_id": "mug", "quantity": 1, "price_cents": 1}]}
    assert client.post("/api/orders", json=cheat).get_json()["total_cents"] == 1200


@pytest.mark.parametrize(
    "change",
    [
        {"items": []},
        {"items": "mug"},
        {"items": ["mug"]},
        {"items": [{"quantity": 1}]},
        {"items": [{"product_id": "mug", "quantity": 0}]},
        {"items": [{"product_id": "mug", "quantity": -3}]},
        {"items": [{"product_id": "mug", "quantity": "2"}]},
        {"items": [{"product_id": "mug", "quantity": True}]},
        {"items": [{"product_id": "mug", "quantity": 100}]},
        {"items": [{"product_id": "mug", "quantity": 1}, {"product_id": "mug", "quantity": 1}]},
        {"items": [{"product_id": "does-not-exist", "quantity": 1}]},
    ],
)
def test_create_order_validation(client, change):
    resp = client.post("/api/orders", json={**VALID, **change})
    assert resp.status_code == 400
    assert resp.get_json()["error"] == "validation failed"
    assert client.get("/api/orders").get_json() == []  # nothing was stored
    assert stock("mug") == 10 and stock("cap") == 5    # and no stock was taken


def test_login_is_required(app):
    stranger = app.test_client()
    assert stranger.get("/api/orders").status_code == 401
    assert stranger.post("/api/orders", json=VALID).status_code == 401
    assert stranger.get("/api/orders/health").status_code == 200  # the load balancer has no login


def test_customers_see_only_their_own_orders_and_the_admin_sees_all(app):
    ali, sara, admin = browser(app, "u1"), browser(app, "u2"), browser(app, "admin", role="admin")
    ali_order = ali.post("/api/orders", json=VALID).get_json()["id"]
    sara_order = sara.post("/api/orders", json=VALID).get_json()["id"]

    assert [o["id"] for o in ali.get("/api/orders").get_json()] == [ali_order]
    assert [o["id"] for o in sara.get("/api/orders").get_json()] == [sara_order]
    assert ali.get(f"/api/orders/{sara_order}").status_code == 404
    assert {o["id"] for o in admin.get("/api/orders").get_json()} == {ali_order, sara_order}
    assert admin.get(f"/api/orders/{sara_order}").status_code == 200


def test_nobody_can_order_as_someone_else(client):
    order = client.post("/api/orders", json={**VALID, "user_id": "u2", "customer": "Sara"}).get_json()
    assert order["user_id"] == "u1" and order["customer"] == "Ali"


def test_the_admin_cannot_place_orders(app):
    assert browser(app, "admin", role="admin").post("/api/orders", json=VALID).status_code == 403


def test_ordering_takes_stock_until_it_is_sold_out(client):
    five_caps = {"items": [{"product_id": "cap", "quantity": 5}]}
    assert client.post("/api/orders", json=five_caps).status_code == 201
    assert stock("cap") == 0
    resp = client.post("/api/orders", json={"items": [{"product_id": "cap", "quantity": 1}]})
    assert resp.status_code == 409
    assert resp.get_json()["details"] == ["Canvas cap is sold out"]


def test_if_one_product_is_short_nothing_is_ordered(client):
    too_many = {"items": [{"product_id": "mug", "quantity": 1}, {"product_id": "cap", "quantity": 6}]}
    resp = client.post("/api/orders", json=too_many)
    assert resp.status_code == 409
    assert resp.get_json()["details"] == ["only 5 left of Canvas cap"]
    assert stock("mug") == 10 and stock("cap") == 5
    assert client.get("/api/orders").get_json() == []


def test_order_sent_to_sqs_when_queue_url_set(client, monkeypatch):
    sqs = boto3.client("sqs")
    url = sqs.create_queue(QueueName="orders")["QueueUrl"]
    monkeypatch.setenv("QUEUE_URL", url)

    order = client.post("/api/orders", json=VALID).get_json()
    assert order["receipt_queued"] is True
    sent = json.loads(sqs.receive_message(QueueUrl=url)["Messages"][0]["Body"])
    assert sent["id"] == order["id"] and sent["total_cents"] == order["total_cents"]


def test_order_still_works_when_the_queue_is_down(client, monkeypatch):
    monkeypatch.setenv("QUEUE_URL", "https://sqs.us-east-1.amazonaws.com/123456789012/missing")
    resp = client.post("/api/orders", json=VALID)
    assert resp.status_code == 201
    assert resp.get_json()["receipt_queued"] is False


def test_every_response_says_which_copy_answered(client, monkeypatch):
    monkeypatch.setattr(orders_module, "COLOR", "green")
    assert client.get("/api/orders").headers["X-Served-By"].startswith("green ")


def test_demo_break_returns_500_but_health_ok(client, monkeypatch):
    monkeypatch.setattr(orders_module, "DEMO_BREAK_ORDERS", True)
    broken = client.get("/api/orders")
    assert broken.status_code == 500
    assert "X-Served-By" in broken.headers
    assert client.get("/api/orders/health").status_code == 200
