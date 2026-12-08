"""Optional interactive Supabase Auth password-login diagnostic."""
import os
from getpass import getpass

from dotenv import load_dotenv
from supabase import create_client

load_dotenv()
client = create_client(os.environ["SUPABASE_URL"], os.environ["SUPABASE_ANON_KEY"])
try:
    client.auth.sign_in_with_password({"email": input("Email: ").strip(), "password": getpass("Password: ")})
    print("Login successful.")
except Exception:
    print("Login failed.")
