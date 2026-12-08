FROM python:3.11-slim

WORKDIR /app

COPY requirements.lock .
RUN pip install --no-cache-dir -r requirements.lock

COPY . .

# Named volumes inherit this ownership on first mount.
RUN mkdir -p /data && chown 1000:1000 /data

USER 1000

EXPOSE 8091
CMD ["python", "server.py"]
