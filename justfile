# Elixir/Docker image used for in-container tasks.

image := "elixir:1.18.4-otp-26-alpine"

# MinIO image and container name for the MinIO integration tests.
# Override to match CI's pinned tag, e.g.
#   minio_image=quay.io/minio/minio:RELEASE.2025-07-23T15-54-02Z just in-docker-minio-test

minio_image := env("minio_image", "minio/minio:latest")
minio_container := "waffle-minio"

# show all recipes
@recipes:
    just --list --justfile {{justfile()}}

# Run the ex_aws_s3 MinIO integration tests from the local copy in
# ./ex_aws_s3 against a MinIO container with a self-signed TLS certificate.
# The test run accepts the self-signed certificate via
# Application.put_env(:ex_aws, :hackney_opts, [insecure: true, ...]) in
# ex_aws_s3/test/test_helper.exs.
in-docker-minio-test:
    #!/usr/bin/env bash
    set -euo pipefail

    app_dir="{{ justfile_directory() }}/ex_aws_s3"

    # Generate a self-signed TLS certificate for MinIO
    certs_dir="$(mktemp -d)"
    echo "Certs dir: ${certs_dir}"
    trap 'docker rm -f {{ minio_container }} >/dev/null 2>&1 || true; rm -rf "$certs_dir"' EXIT

    openssl req -x509 -newkey rsa:2048 -nodes \
        -keyout "$certs_dir/private.key" \
        -out "$certs_dir/public.crt" \
        -days 1 \
        -subj "/CN=localhost" \
        -addext "subjectAltName=DNS:localhost,IP:127.0.0.1" \
        2>/dev/null

    docker rm -f {{ minio_container }} >/dev/null 2>&1 || true
    docker run -d \
        --name {{ minio_container }} \
        -p 9000:9000 \
        -v "$certs_dir:/root/.minio/certs:ro" \
        -e MINIO_ROOT_USER=minio \
        -e MINIO_ROOT_PASSWORD=miniosecret \
        -e MINIO_NOTIFY_WEBHOOK_ENABLE_testhook=on \
        -e MINIO_NOTIFY_WEBHOOK_ENDPOINT_testhook=http://localhost:9999 \
        {{ minio_image }} \
        server /data --address ":9000"

    echo "Waiting for MinIO (TLS) to be ready..."
    timeout 60s bash -c 'until curl -fsk https://localhost:9000/minio/health/live >/dev/null; do echo "  not ready yet..."; sleep 2; done'

    docker run --rm \
        --network host \
        -v "$app_dir:/app" \
        -w /app \
        -e MIX_TEST_EX_AWS_MINIO=true \
        -e MINIO_SCHEME=https:// \
        -e MINIO_HOSTNAME=localhost \
        -e MINIO_PORT=9000 \
        "{{ image }}" \
        sh -c "mix local.hex --force && mix local.rebar --force && mix deps.get && mix test.minio"
