import os
from pathlib import Path

from dotenv import load_dotenv
from google.oauth2.credentials import Credentials
from googleapiclient.discovery import build
from googleapiclient.http import MediaFileUpload

# Resolve .env from the project root, independent of the current directory.
load_dotenv(Path(__file__).resolve().parents[1] / ".env")


def authenticate_google_drive():
    """Create Google Drive credentials from OAuth values in .env."""
    required = (
        "GOOGLE_DRIVE_CLIENT_ID",
        "GOOGLE_DRIVE_CLIENT_SECRET",
        "GOOGLE_DRIVE_REFRESH_TOKEN",
    )
    missing = [name for name in required if not os.getenv(name)]
    if missing:
        raise ValueError(f"Missing required environment variables: {', '.join(missing)}")

    return Credentials(
        token=os.getenv("GOOGLE_DRIVE_ACCESS_TOKEN"),
        refresh_token=os.environ["GOOGLE_DRIVE_REFRESH_TOKEN"],
        token_uri=os.getenv(
            "GOOGLE_DRIVE_TOKEN_URI", "https://oauth2.googleapis.com/token"
        ),
        client_id=os.environ["GOOGLE_DRIVE_CLIENT_ID"],
        client_secret=os.environ["GOOGLE_DRIVE_CLIENT_SECRET"],
    )


def upload_file(creds):
    """Upload the configured file to the configured Google Drive folder."""
    try:
        file_path_value = os.getenv("GOOGLE_DRIVE_UPLOAD_FILE")
        folder_id = os.getenv("GOOGLE_DRIVE_FOLDER_ID")
        if not file_path_value or not folder_id:
            raise ValueError(
                "Set GOOGLE_DRIVE_UPLOAD_FILE and GOOGLE_DRIVE_FOLDER_ID in .env"
            )

        file_path = Path(file_path_value).expanduser()
        if not file_path.is_file():
            raise FileNotFoundError(f"Upload file does not exist: {file_path}")

        service = build("drive", "v3", credentials=creds)
        file_metadata = {
            "name": os.getenv("GOOGLE_DRIVE_UPLOAD_NAME", file_path.name),
            "parents": [folder_id],
        }
        media = MediaFileUpload(str(file_path), resumable=True)

        print(f"Uploading '{file_path}' to Google Drive...")
        uploaded = (
            service.files()
            .create(body=file_metadata, media_body=media, fields="id")
            .execute()
        )
        print(f"Success! File ID: {uploaded.get('id')}")
    except Exception as error:
        print(f"An error occurred: {error}")


if __name__ == "__main__":
    upload_file(authenticate_google_drive())
