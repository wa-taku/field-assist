FROM python:3.13-slim
RUN useradd --create-home app
WORKDIR /app
COPY requirements.lock .
RUN pip install --no-cache-dir --require-hashes -r requirements.lock
COPY api api
COPY agent agent
COPY recorder recorder
COPY glossary.json .
USER app
