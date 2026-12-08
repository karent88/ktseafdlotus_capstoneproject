import os
from dotenv import load_dotenv
from supabase import create_client

# Load environment variables from .env file
load_dotenv()

url = os.getenv("SUPABASE_URL")
key = os.getenv("SUPABASE_SERVICE_ROLE_KEY")

if not url or not key:
    raise RuntimeError("Set SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY in .env")

# Initialize the Supabase client
supabase = create_client(url, key)

# Read/select data from your table
response = supabase.table("customer_order").select("*").execute()

# Print the retrieved data
print(response.data)
