import os
from google import genai
from google.genai import types
from flask import Flask, request, jsonify, render_template

model = genai.GenerativeModel(model_name="gpt-4o-mini")

app = Flask(__name__)

@app.route('/')
def home():
    return render_template('index.html')

@app.route('/chat', methods=['POST'])
def chat():
    user_input = request.json.get('message')
    if not user_input:
        return jsonify({"error": "No message provided"}), 400

    # Generate a response using the Generative AI model
    response = model.generate(user_input)
    
    return jsonify({
        "status": "success",
        "response": response
    })


