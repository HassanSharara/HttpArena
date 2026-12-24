#!/usr/bin/env -S falcon host
# frozen_string_literal: true

require "falcon/environment/rack"

service "rack-falcon-http" do
  include Falcon::Environment::Rack

  endpoint do
    Async::HTTP::Endpoint.parse("http://0.0.0.0:8080").with(
      protocol: Async::HTTP::Protocol::HTTP11
    )
  end
end

service "rack-falcon-https" do
  include Falcon::Environment::Rack

  ssl_context do
    OpenSSL::SSL::SSLContext.new.tap do |context|
      context.add_certificate(
        OpenSSL::X509::Certificate.new(File.read(ENV.fetch("TLS_CERT", "/certs/server.crt"))),
        OpenSSL::PKey.read(File.read(ENV.fetch("TLS_KEY", "/certs/server.key")))
      )
    end
  end

  endpoint do
    Async::HTTP::Endpoint.parse("https://0.0.0.0:8081").with(
      protocol: Async::HTTP::Protocol::HTTP11,
      ssl_context: ssl_context
    )
  end
end
