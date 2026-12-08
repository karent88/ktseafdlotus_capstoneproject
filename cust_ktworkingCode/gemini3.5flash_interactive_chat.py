import sys
import os
import time
from google import genai
from google.genai import types
from dotenv import load_dotenv
from pypdf import PdfReader
from docx import Document as DocxDocument
import openpyxl
from pptx import Presentation

# --- DOCUMENT PARSING UTILITIES ---

def extract_text_from_pdf(file_path):
    """Extracts plain text from all pages of a PDF."""
    try:
        reader = PdfReader(file_path)
        text = ""
        for i, page in enumerate(reader.pages):
            page_text = page.extract_text()
            if page_text:
                text += f"\n--- PDF Page {i+1} ---\n{page_text}"
        return text
    except Exception as e:
        return f"[Error reading PDF {os.path.basename(file_path)}: {e}]"

def extract_text_from_docx(file_path):
    """Extracts plain text from paragraphs and tables in a Word file."""
    try:
        doc = DocxDocument(file_path)
        text = []
        for paragraph in doc.paragraphs:
            if paragraph.text.strip():
                text.append(paragraph.text)
        for table in doc.tables:
            for row in table.rows:
                row_text = [cell.text.strip() for cell in row.cells if cell.text.strip()]
                if row_text:
                    text.append(" | ".join(row_text))
        return "\n".join(text)
    except Exception as e:
        return f"[Error reading DOCX {os.path.basename(file_path)}: {e}]"

def extract_text_from_xlsx(file_path):
    """Extracts and formats grid cell data from an Excel workbook into text lines."""
    try:
        wb = openpyxl.load_workbook(file_path, data_only=True)
        text = []
        for sheet in wb.sheetnames:
            ws = wb[sheet]
            text.append(f"\n--- Sheet: {sheet} ---")
            for row in ws.iter_rows(values_only=True):
                row_str = " | ".join([str(cell).strip() for cell in row if cell is not None])
                if row_str.strip():
                    text.append(row_str)
        return "\n".join(text)
    except Exception as e:
        return f"[Error reading XLSX {os.path.basename(file_path)}: {e}]"

def extract_text_from_pptx(file_path):
    """Extracts plain text from all text shapes and tables inside a PowerPoint presentation."""
    try:
        prs = Presentation(file_path)
        text = []
        for i, slide in enumerate(prs.slides):
            text.append(f"\n--- Slide {i+1} ---")
            for shape in slide.shapes:
                if hasattr(shape, "text") and shape.text.strip():
                    text.append(shape.text.strip())
                if shape.has_table:
                    for row in shape.table.rows:
                        row_text = [cell.text.strip() for cell in row.cells if cell.text.strip()]
                        if row_text:
                            text.append(" | ".join(row_text))
        return "\n".join(text)
    except Exception as e:
        return f"[Error reading PPTX {os.path.basename(file_path)}: {e}]"

# --- DYNAMIC CHUNK SLICER FUNCTION ---

def dynamic_chunk_slicer(text, chunk_size=1500, overlap=300):
    """
    Slices raw text into semantic overlapping chunks dynamically.
    Ensures that context bridges stay intact without string token overruns.
    """
    if not text or len(text) <= chunk_size:
        return [text] if text else []
        
    chunks = []
    start = 0
    text_length = len(text)
    
    while start < text_length:
        end = start + chunk_size
        
        if end < text_length:
            lookback_limit = max(start, end - 150)
            break_point = -1
            
            break_point = text.rfind('\n', lookback_limit, end)
            
            if break_point == -1:
                break_point = text.rfind('. ', lookback_limit, end)
                if break_point != -1:
                    break_point += 1
                    
            if break_point != -1:
                end = break_point
        
        chunk_content = text[start:end].strip()
        if chunk_content:
            chunks.append(chunk_content)
            
        start = end - overlap
        if start >= text_length or (end >= text_length):
            break
            
    return chunks

def build_folder_context(folder_path="docs"):
    """Scans a target folder, parses items, and returns dynamically sliced text segments."""
    
  

    if not os.path.exists(folder_path):
        os.makedirs(folder_path)
        print(f"📁 Created empty folder: '{folder_path}'. Place your documents inside it.")
        return ""

    supported_extensions = ('.pdf', '.docx', '.xlsx', '.pptx')

    print ("88 Folder Path is :", folder_path)

    files = [f for f in os.listdir(folder_path) if f.lower().endswith(supported_extensions)]
    
    if not files:
        print(f"🗀 No supported documents found in the '{folder_path}' folder.")
        return ""

    print(f"📚 Scanning '{folder_path}' folder for files...")
    all_chunks = []
    
    for file_name in files:
        file_path = os.path.join(folder_path, file_name)
        print(f"   -> Processing: {file_name}")
        
        _, ext = os.path.splitext(file_name)
        ext = ext.lower()
        
        if ext == '.pdf':
            content = extract_text_from_pdf(file_path)
        elif ext == '.docx':
            content = extract_text_from_docx(file_path)
        elif ext == '.xlsx':
            content = extract_text_from_xlsx(file_path)
        elif ext == '.pptx':
            content = extract_text_from_pptx(file_path)
        else:
            continue

        file_chunks = dynamic_chunk_slicer(content, chunk_size=1500, overlap=300)
        
        for i, chunk in enumerate(file_chunks):
            chunk_header = f"=== FILE: {file_name} [Segment {i+1}/{len(file_chunks)}] ===\n{chunk}\n"
            all_chunks.append(chunk_header)
            
    return "\n".join(all_chunks)

# --- GOOGLE GEMINI API INITIALIZATION ---
PROJECT_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
load_dotenv(os.path.join(PROJECT_ROOT, ".env"))
GEMINI_API_KEY = os.getenv("GEMINI_API_KEY") or os.getenv("GOOGLE_API_KEY")
if not GEMINI_API_KEY:
    raise RuntimeError(
        "Google Gemini API key not found. Add GEMINI_API_KEY=your_key to the project .env file."
    )

GEMINI_MODEL = os.getenv("GEMINI_MODEL", "")
print(f"Initializing Google Gemini model: {GEMINI_MODEL}...")
client = genai.Client(api_key=GEMINI_API_KEY)
document_context = build_folder_context("docs")

MAX_CHARS = 45000 
if len(document_context) > MAX_CHARS:
    print(f"⚠️ Warning: Context truncated from {len(document_context)} to {MAX_CHARS} characters to prevent token crash.")
    document_context = document_context[:MAX_CHARS] + "\n\n[Context truncated due to size limits...]"

system_content = (
    "You are an human resource assistant. Use the following document segments to accurately answer questions. "
    "Provide direct, concise answers without showing any internal reasoning monologue.\n\n"
    f"--- START DOCUMENT CONTEXT ---\n{document_context}\n--- END DOCUMENT CONTEXT ---"
)

chat = client.chats.create(
    model=GEMINI_MODEL,
    config=types.GenerateContentConfig(
        system_instruction=system_content,
        temperature=0.5,
        max_output_tokens=4096,
    ),
)

print("\n🤖 Setup Complete! You can start chatting below.")
print("👉 Type 'exit' or 'quit' to close the program.\n" + "-"*50)

# --- CONTINUOUS CHAT LOOP WITH LIVE PERFORMANCE PROFILER ---
while True:
    try:
        user_input = input("\nYou: ")

        if user_input.strip().lower() in ['exit', 'quit']:
            print("\nGoodbye!")
            break

        if not user_input.strip():
            continue

        print("AI: Thinking...", end="\r", flush=True)
        start_time = time.perf_counter()

        response = chat.send_message(user_input)

        execution_seconds = time.perf_counter() - start_time
        ai_response = response.text or "(Gemini returned an empty response.)"
        usage = response.usage_metadata
        completion_tokens = usage.candidates_token_count if usage else 0
        tokens_per_second = (
            completion_tokens / execution_seconds
            if execution_seconds > 0 and completion_tokens > 0
            else 0.0
        )

        sys.stdout.write("\033[K")
        print(f"AI: {ai_response}")
        print(
            f"[ {completion_tokens} tokens generated in {execution_seconds:.2f}s total "
            f"| Speed: {tokens_per_second:.2f} tokens/sec ]"
        )

    except KeyboardInterrupt:
        print("\nChat session interrupted. Goodbye!")
        break
    except Exception as e:
        print(f"Google Gemini API error: {e}")
