import pytest

from app import create_app


@pytest.fixture
def client():
    return create_app().test_client()


def test_health(client):
    resp = client.get("/api/users/health")
    assert resp.status_code == 200
    body = resp.get_json()
    assert body["status"] == "healthy"
    assert body["service"] == "users"
    assert "version" in body and "color" in body


def test_create_and_get_user(client):
    resp = client.post("/api/users", json={"name": "Ali", "email": "ali@example.com"})
    assert resp.status_code == 201
    user = resp.get_json()
    assert user["name"] == "Ali"

    assert client.get(f"/api/users/{user['id']}").get_json() == user
    assert client.get("/api/users").get_json() == [user]


@pytest.mark.parametrize(
    "payload",
    [
        {"email": "a@b.com"},                   # missing name
        {"name": "   ", "email": "a@b.com"},    # blank name
        {"name": "Ali", "email": "not-email"},  # bad email
        {"name": "x" * 101, "email": "a@b.com"},
    ],
)
def test_create_user_validation(client, payload):
    resp = client.post("/api/users", json=payload)
    assert resp.status_code == 400
    assert resp.get_json()["error"] == "validation failed"


def test_non_json_body_rejected(client):
    resp = client.post("/api/users", data="hello", content_type="text/plain")
    assert resp.status_code == 400


def test_unknown_user_404(client):
    assert client.get("/api/users/nope").status_code == 404
