"""Optional Supabase Auth signup utility; credentials are read at runtime."""
import os
from getpass import getpass

from dotenv import load_dotenv
from supabase import create_client

load_dotenv()
url = os.environ["SUPABASE_URL"]
key = os.environ["SUPABASE_ANON_KEY"]
email = input("Email: ").strip()
password = getpass("Password: ")
client = create_client(url, key)
client.auth.sign_up({"email": email, "password": password})
print("Signup request submitted. Follow the configured email confirmation flow.")
