import pytest
from moto import mock_aws

import auth
import db
from app import USERS_TABLE, create_app

ALI = {"name": "Ali", "email": "ali@example.com", "password": "correct horse"}


@pytest.fixture
def app(monkeypatch):
    monkeypatch.setenv("ADMIN_USERNAME", "test-admin")
    monkeypatch.setenv("ADMIN_PASSWORD", "test-password")
    with mock_aws():  # an in-process fake AWS, so the real DynamoDB code is what gets tested
        db.client.cache_clear()
        db.client().create_table(
            TableName=USERS_TABLE,
            KeySchema=[{"AttributeName": "id", "KeyType": "HASH"}],
            AttributeDefinitions=[{"AttributeName": "id", "AttributeType": "S"}],
            BillingMode="PAY_PER_REQUEST",
        )
        yield create_app()


@pytest.fixture
def client(app):
    return app.test_client()


def test_health(client):
    body = client.get("/api/users/health").get_json()
    assert body["status"] == "healthy" and body["service"] == "users"
    assert "version" in body and "color" in body


def test_signup_logs_you_in(client):
    resp = client.post("/api/users/signup", json=ALI)
    assert resp.status_code == 201
    cookie = resp.headers["Set-Cookie"]
    assert "HttpOnly" in cookie and "SameSite=Strict" in cookie
    me = client.get("/api/users/me").get_json()["user"]
    assert me["name"] == "Ali" and me["role"] == "customer"


def test_password_is_stored_hashed(client):
    client.post("/api/users/signup", json=ALI)
    stored = db.list_all(USERS_TABLE)[0]
    assert ALI["password"] not in str(stored)
    assert stored["password_hash"].startswith("scrypt:")


def test_login_and_logout(app, client):
    client.post("/api/users/signup", json=ALI)
    other_browser = app.test_client()
    assert other_browser.get("/api/users/me").get_json()["user"] is None
    resp = other_browser.post("/api/users/login", json={"email": " ALI@example.com ", "password": ALI["password"]})
    assert resp.status_code == 200
    assert other_browser.get("/api/users/me").get_json()["user"]["name"] == "Ali"
    other_browser.post("/api/users/logout")
    assert other_browser.get("/api/users/me").get_json()["user"] is None


def test_wrong_password_and_unknown_email_get_the_same_answer(client, app):
    client.post("/api/users/signup", json=ALI)
    browser = app.test_client()
    wrong = browser.post("/api/users/login", json={"email": ALI["email"], "password": "nope nope"})
    unknown = browser.post("/api/users/login", json={"email": "who@example.com", "password": "nope nope"})
    assert wrong.status_code == unknown.status_code == 401
    assert wrong.get_json() == unknown.get_json()


def test_an_email_can_sign_up_only_once(client):
    assert client.post("/api/users/signup", json=ALI).status_code == 201
    again = client.post("/api/users/signup", json={**ALI, "name": "Someone else", "email": "Ali@Example.com"})
    assert again.status_code == 409
    assert db.list_all(USERS_TABLE)[0]["name"] == "Ali"


@pytest.mark.parametrize("change", [{"name": "  "}, {"name": "x" * 101}, {"email": "not-email"}, {"password": "short"}, {"password": None}])
def test_signup_validation(client, change):
    resp = client.post("/api/users/signup", json={**ALI, **change})
    assert resp.status_code == 400
    assert resp.get_json()["error"] == "validation failed"


def test_non_json_body_rejected(client):
    assert client.post("/api/users/signup", data="hello", content_type="text/plain").status_code == 400


def test_admin_login(client):
    assert client.post("/api/users/admin-login", json={"username": "test-admin", "password": "wrong"}).status_code == 401
    assert client.post("/api/users/admin-login", json={"username": "test-admin", "password": "test-password"}).status_code == 200
    assert client.get("/api/users/me").get_json()["user"]["role"] == "admin"


def test_admin_login_is_off_when_not_configured(client, monkeypatch):
    monkeypatch.setenv("ADMIN_USERNAME", "")
    monkeypatch.setenv("ADMIN_PASSWORD", "")
    assert client.post("/api/users/admin-login", json={"username": "", "password": ""}).status_code == 401


def test_only_the_admin_can_list_customers(app, client):
    assert app.test_client().get("/api/users").status_code == 401
    client.post("/api/users/signup", json=ALI)
    assert client.get("/api/users").status_code == 403
    client.post("/api/users/admin-login", json={"username": "test-admin", "password": "test-password"})
    listed = client.get("/api/users").get_json()
    assert [set(u) for u in listed] == [{"id", "name", "email"}]  # no password hashes


def test_a_changed_cookie_is_rejected(client):
    token = auth.make_token("u1", "Ali", "customer")
    client.set_cookie(auth.COOKIE, token[:-2] + ("AA" if token[-2:] != "AA" else "BB"))
    assert client.get("/api/users/me").get_json()["user"] is None
