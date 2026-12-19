import json
from pathlib import Path

import pytest
from moto import mock_aws

import auth
import db
from app import PRODUCTS_TABLE, create_app

CATALOG = json.loads((Path(__file__).parents[1] / "catalog.json").read_text())


def login(client, role):
    client.set_cookie(auth.COOKIE, auth.make_token("someone", "Someone", role))


@pytest.fixture
def client():
    with mock_aws():  # an in-process fake AWS, so the real DynamoDB code is what gets tested
        db.client.cache_clear()
        db.client().create_table(
            TableName=PRODUCTS_TABLE,
            KeySchema=[{"AttributeName": "id", "KeyType": "HASH"}],
            AttributeDefinitions=[{"AttributeName": "id", "AttributeType": "S"}],
            BillingMode="PAY_PER_REQUEST",
        )
        for product in CATALOG:
            db.put(PRODUCTS_TABLE, product)
        yield create_app().test_client()


def test_health(client):
    body = client.get("/api/products/health").get_json()
    assert body["status"] == "healthy" and body["service"] == "products"


def test_list_products_sorted_by_name(client):
    products = client.get("/api/products").get_json()
    assert len(products) == len(CATALOG)
    assert [p["name"] for p in products] == sorted(p["name"] for p in CATALOG)


def test_get_one_product(client):
    assert client.get("/api/products/mug").get_json()["price_cents"] == 1200


def test_unknown_product_404(client):
    assert client.get("/api/products/nope").status_code == 404


def test_catalog_is_valid():
    assert len({p["id"] for p in CATALOG}) == len(CATALOG)
    for product in CATALOG:
        assert set(product) == {"id", "name", "category", "price_cents", "description", "stock"}
        assert isinstance(product["price_cents"], int) and product["price_cents"] > 0


def test_the_admin_can_change_stock(client):
    login(client, "admin")
    assert client.patch("/api/products/mug", json={"stock": 0}).get_json()["stock"] == 0
    assert client.get("/api/products/mug").get_json()["stock"] == 0
    assert client.patch("/api/products/nope", json={"stock": 5}).status_code == 404


def test_nobody_else_can_change_stock(client):
    assert client.patch("/api/products/mug", json={"stock": 999}).status_code == 401
    login(client, "customer")
    assert client.patch("/api/products/mug", json={"stock": 999}).status_code == 403
    assert client.get("/api/products/mug").get_json()["stock"] != 999


@pytest.mark.parametrize("bad", [-1, 10000, "5", 1.5, True, None])
def test_stock_validation(client, bad):
    login(client, "admin")
    assert client.patch("/api/products/mug", json={"stock": bad}).status_code == 400
