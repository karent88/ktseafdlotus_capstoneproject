import pytest
from fastapi.testclient import TestClient
from argon2 import PasswordHasher

from app import dependencies, main

PH = PasswordHasher()
USERS = {
    "buyer": {"user_id": "buyer", "user_role": "purchaser", "password_hash": PH.hash("correct-password")},
    "accountant": {"user_id": "accountant", "user_role": "finance", "password_hash": PH.hash("correct-password")},
    "admin": {"user_id": "admin", "user_role": "administrator", "password_hash": PH.hash("correct-password")},
    "no-role": {"user_id": "no-role", "user_role": "", "password_hash": PH.hash("correct-password")},
}
MENUS = {
    "purchaser": [{"name": "Purchase Orders", "url": "/purchase-orders"}],
    "finance": [{"name": "Finance", "url": "/finance"}],
    "administrator": [{"name": "User Management", "url": "/admin/users"}],
}


@pytest.fixture(autouse=True)
def mocked_repositories(monkeypatch):
    def find_user(user_id):
        if user_id == "offline":
            raise ConnectionError("mock database unavailable")
        return USERS.get(user_id)

    monkeypatch.setattr(main, "find_user", find_user)
    monkeypatch.setattr(dependencies, "find_user", find_user)
    monkeypatch.setattr(main, "menu_for_role", lambda role: MENUS.get(role, []))
    main.LOGIN_ATTEMPTS.clear()


@pytest.fixture
def client():
    with TestClient(main.app) as test_client:
        yield test_client


def csrf(client):
    page = client.get("/")
    assert page.status_code == 200
    return page.text.split('name="csrf_token" value="')[1].split('"')[0]


def sign_in(client, user_id="buyer", password="correct-password"):
    return client.post("/login", data={"user_id": user_id, "password": password, "csrf_token": csrf(client)}, follow_redirects=False)


def test_login_page_loads(client):
    response = client.get("/")
    assert response.status_code == 200
    assert "Precision in Seafood" in response.text


def test_valid_login_and_role_menu(client):
    response = sign_in(client)
    assert response.status_code == 303
    dashboard = client.get("/dashboard")
    assert "Purchase Orders" in dashboard.text
    assert "Finance" not in dashboard.text


def test_invalid_credentials_rejected(client):
    response = sign_in(client, password="wrong")
    assert response.status_code == 401
    assert "Invalid user ID or password" in response.text


def test_hash_never_rendered(client):
    sign_in(client)
    assert USERS["buyer"]["password_hash"] not in client.get("/dashboard").text


def test_dashboard_requires_authentication(client):
    assert client.get("/dashboard", follow_redirects=False).status_code == 303


def test_other_role_gets_its_own_menu(client):
    sign_in(client, "accountant")
    page = client.get("/dashboard")
    assert "Finance" in page.text
    assert "Purchase Orders" not in page.text


def test_purchaser_cannot_open_admin_route(client):
    sign_in(client)
    assert client.get("/admin/users").status_code == 403


def test_role_change_in_trusted_repository_takes_effect(client, monkeypatch):
    sign_in(client)
    assert client.get("/admin/users").status_code == 403
    changed = {**USERS["buyer"], "user_role": "administrator"}
    monkeypatch.setattr(dependencies, "find_user", lambda user_id: changed)
    assert client.get("/admin/users").status_code == 200


def test_logout_clears_session(client):
    sign_in(client)
    token = csrf(client)
    response = client.post("/logout", data={"csrf_token": token}, follow_redirects=False)
    assert response.status_code == 303
    assert client.get("/dashboard", follow_redirects=False).status_code == 303


def test_missing_role_does_not_authenticate(client):
    response = sign_in(client, "no-role")
    assert response.status_code == 401


def test_supabase_failure_is_graceful(client):
    response = sign_in(client, "offline")
    assert response.status_code == 503
    assert "temporarily unavailable" in response.text
