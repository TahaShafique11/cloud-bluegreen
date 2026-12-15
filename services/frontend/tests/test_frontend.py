import json
from pathlib import Path

import pytest

from app import create_app


@pytest.fixture
def client():
    return create_app().test_client()


def test_health(client):
    resp = client.get("/health")
    assert resp.status_code == 200
    body = resp.get_json()
    assert body["status"] == "healthy"
    assert body["service"] == "frontend"
    assert "version" in body and "color" in body


def test_index_page_renders(client):
    resp = client.get("/")
    assert resp.status_code == 200
    html = resp.get_data(as_text=True)
    for element_id in ("login", "shop", "orders", "stock", "customers", "system", "place-order", "tracker", "split"):
        assert f'id="{element_id}"' in html


def test_page_files_are_served(client):
    for path in ("/static/app.js", "/static/style.css", "/static/img/mug.svg"):
        assert client.get(path).status_code == 200


def test_every_catalog_product_has_a_picture(client):
    catalog = Path(__file__).parents[2] / "products" / "catalog.json"
    for product in json.loads(catalog.read_text()):
        assert client.get(f"/static/img/{product['id']}.svg").status_code == 200, product["id"]


def test_only_same_origin_urls(client):
    page = client.get("/").get_data(as_text=True) + client.get("/static/app.js").get_data(as_text=True)
    assert "http://" not in page and "https://" not in page  # no hard-coded hosts, so no CORS needed


def test_unknown_path_404(client):
    assert client.get("/nope").status_code == 404
