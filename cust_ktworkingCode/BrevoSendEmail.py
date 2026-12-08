"""Send a simple SMTP test message using local environment settings."""
import os
import smtplib
from email.mime.text import MIMEText

from dotenv import load_dotenv


load_dotenv()
host = os.environ["SMTP_HOST"]
port = int(os.getenv("SMTP_PORT", "587"))
username = os.environ["SMTP_USER"]
password = os.environ["SMTP_PASSWORD"]
sender = os.environ.get("SMTP_FROM", username)
recipient = os.environ["SMTP_TEST_RECIPIENT"]

message = MIMEText("SMTP test message.", "plain")
message["Subject"] = "SMTP test"
message["From"] = sender
message["To"] = recipient

with smtplib.SMTP(host, port, timeout=30) as server:
    server.ehlo()
    server.starttls()
    server.ehlo()
    server.login(username, password)
    refused = server.send_message(message)
    if refused:
        raise smtplib.SMTPRecipientsRefused(refused)
    print(f"SMTP server accepted the test message for {recipient}.")
