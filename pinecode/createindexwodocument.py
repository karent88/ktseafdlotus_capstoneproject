import os
from pinecone import Pinecone, ServerlessSpec

# Initialize the Pinecone client
pc = Pinecone(api_key=os.environ.get("pcsk_66ZQNd_SoBQ9adijXNaEMQgDG7NhTAPb7AwjrZKKwDLgHaGCuH8KoNoZsReWeAFRqdjy1J"))

index_name = "activity4-16nov26-n8n-v3"

# Create the index without a document schema
if not pc.has_index(index_name):
  pc.create_index(
      name=index_name,
      dimension=1536,  # Must match your embedding model's output size
      metric="cosine",  # Options: 'cosine', 'euclidean', 'dotproduct'
      spec=ServerlessSpec(cloud="aws", region="us-east-1"),
  )

# Connect to the index
index = pc.Index(index_name)