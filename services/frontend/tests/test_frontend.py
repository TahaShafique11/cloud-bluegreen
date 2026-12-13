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
    for element_id in ("user-form", "order-form", "orders-body", "who"):
        assert f'id="{element_id}"' in html


def test_index_uses_same_origin_relative_urls(client):
    html = client.get("/").get_data(as_text=True)
    assert '"/api/orders/health"' in html
    assert "http://" not in html and "https://" not in html  # no hard-coded hosts, so no CORS needed


def test_unknown_path_404(client):
    assert client.get("/nope").status_code == 404
