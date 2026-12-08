import os

# Automated tests use TestClient over HTTP, so cookies must use local development settings.
os.environ["ENVIRONMENT"] = "development"
