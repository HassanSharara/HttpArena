FROM ruby:4.1.0-preview2-slim

RUN apt-get update && \
    apt-get install -y --no-install-recommends build-essential git libpq-dev libyaml-dev libjemalloc2 libpq5 && \
    rm -rf /var/lib/apt/lists/*

# Use Jemalloc
ENV LD_PRELOAD=libjemalloc.so.2

# YJIT is enabled by Rails
# ENV RUBY_YJIT_ENABLE=1
ENV RACK_ENV=production
ENV THREADS=1

WORKDIR /app

COPY Gemfile* .
RUN bundle config set deployment 'true'
RUN bundle install --jobs=$(nproc)

COPY . .

EXPOSE 8080 8081

CMD ["bundle", "exec", "falcon", "host"]
