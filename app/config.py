import os
from dataclasses import dataclass

from dotenv import load_dotenv

load_dotenv()


@dataclass(frozen=True)
class Settings:
    supabase_url: str = os.getenv("SUPABASE_URL", "")
    supabase_service_role_key: str = os.getenv("SUPABASE_SERVICE_ROLE_KEY", "")
    session_secret_key: str = os.getenv("SESSION_SECRET_KEY", "")
    environment: str = os.getenv("ENVIRONMENT", "development").lower()
    gemini_api_key: str = os.getenv("GEMINI_API_KEY") or os.getenv("GOOGLE_API_KEY", "")
    gemini_model: str = os.getenv("GEMINI_MODEL", "gemini-3.5-flash-lite")
    approved_folder_id: str = os.getenv("GOOGLE_DRIVE_APPROVED_FOLDER_ID", "")
    pending_folder_id: str = os.getenv("GOOGLE_DRIVE_PENDING_FOLDER_ID", "")
    google_oauth_client_id: str = os.getenv("GOOGLE_OAUTH_CLIENT_ID", "")
    google_oauth_client_secret: str = os.getenv("GOOGLE_OAUTH_CLIENT_SECRET", "")
    google_oauth_refresh_token: str = os.getenv("GOOGLE_OAUTH_REFRESH_TOKEN", "")
    google_oauth_access_token: str = os.getenv("GOOGLE_OAUTH_ACCESS_TOKEN", "")

    @property
    def production(self) -> bool:
        return self.environment == "production"

    @property
    def database_configured(self) -> bool:
        return bool(self.supabase_url and self.supabase_service_role_key)


settings = Settings()
