from flask import Flask, render_template, request, jsonify
from google import genai
import os
from dotenv import load_dotenv

# Load environment variables from .env file
load_dotenv()

# Optional safety check (helps learners debug quickly)
api_key = os.getenv("GEMINI_API_KEY")
model_name = os.getenv("GEMINI_MODEL")

if not api_key:
    raise ValueError("GEMINI_API_KEY not found. Make sure it's set in your .env file.")

app = Flask(__name__)

# Configure Gemini
client = genai.Client(api_key=api_key)


@app.route("/")
def home():
    return render_template("index.html")

@app.route("/chat", methods=["POST"])
def chat():
    user_message = request.json.get("message")

    if not user_message:
        return jsonify({"error": "No message provided"}), 400

    try:
        # 2. Pass the model string directly into the generate_content call
        response = client.models.generate_content(
            model=model_name,
            contents=user_message
        )
        return jsonify({"response": response.text})
    except Exception as e:
        return jsonify({"error": str(e)}), 500

if __name__ == "__main__":
    app.run(debug=True)
