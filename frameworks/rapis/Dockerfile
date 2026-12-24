FROM python:3.14-slim
WORKDIR /app
RUN pip install --no-cache-dir "rapis[standard]==0.2.0" "granian==2.8.10" \
    "uvloop==0.24.0" "msgspec==0.23.0" "click==8.5.1"
COPY app.py start.sh ./
EXPOSE 8080 8081
CMD ["bash", "start.sh"]
