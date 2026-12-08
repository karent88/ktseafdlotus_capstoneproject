"""Read the ERPNext customer master using credentials from the environment."""
import json
import os
from urllib.error import HTTPError, URLError
from urllib.parse import urlencode
from urllib.request import Request, urlopen


base_url = os.environ["ERPNEXT_BASE_URL"].rstrip("/")
api_key = os.environ["ERPNEXT_API_KEY"]
api_secret = os.environ["ERPNEXT_API_SECRET"]
params = urlencode({"fields": json.dumps(["name", "customer_name", "customer_group", "territory"])})
request = Request(
    f"{base_url}/api/resource/Customer?{params}",
    headers={
        "Authorization": f"token {api_key}:{api_secret}",
        "Accept": "application/json",
    },
)

try:
    with urlopen(request, timeout=30) as response:
        customers = json.loads(response.read().decode("utf-8")).get("data", [])
    print("--- Customer List ---")
    for customer in customers:
        print(
            f"ID: {customer.get('name')} | Name: {customer.get('customer_name')} "
            f"| Group: {customer.get('customer_group')} | Territory: {customer.get('territory')}"
        )
except (HTTPError, URLError, TimeoutError, json.JSONDecodeError) as exc:
    print(f"Could not read ERPNext customers ({type(exc).__name__}).")
