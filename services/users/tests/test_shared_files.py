"""auth.py and db.py are copied into each service so every image builds from its own folder.
A copy that drifts would break logins between services, so the PR fails if they differ."""
from pathlib import Path

import pytest

SERVICES = Path(__file__).parents[2]


@pytest.mark.parametrize("name, others", [("auth.py", ["orders", "products", "receipts"]), ("db.py", ["orders", "products"])])
def test_copies_are_identical(name, others):
    original = (SERVICES / "users" / name).read_text()
    for service in others:
        assert (SERVICES / service / name).read_text() == original, f"services/{service}/{name} differs from users/{name}"
