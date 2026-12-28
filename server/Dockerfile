FROM python:3.13-slim
RUN useradd --create-home app
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY api api
COPY agent agent
COPY recorder recorder
COPY glossary.json .
USER app
