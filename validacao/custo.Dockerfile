FROM debian:bookworm
# bash, setsid, timeout and coreutils are already in the base image.
RUN apt-get update \
  && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends hyperfine python3 sqlite3 \
  && rm -rf /var/lib/apt/lists/*
