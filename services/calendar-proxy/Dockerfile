FROM python:3.11-slim

WORKDIR /app

COPY requirements.lock .
RUN pip install --no-cache-dir -r requirements.lock

COPY . .

USER 1000

EXPOSE 8080
CMD ["python", "server.py"]
