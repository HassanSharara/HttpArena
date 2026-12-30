#pragma once
#include <openssl/err.h>
#include <openssl/ssl.h>
#include <signal.h>

static SSL_CTX *context;
static yyjson_doc *dataset;
static const char *setting(const char *key, const char *fallback) {
  auto value = getenv(key);
  return value ? value : fallback;
}
static void initTLS() {
  signal(SIGPIPE, SIG_IGN);
  context = SSL_CTX_new(TLS_server_method());
  if (!context || !SSL_CTX_set_min_proto_version(context, TLS1_2_VERSION) ||
      SSL_CTX_use_certificate_chain_file(
          context, setting("TLS_CERT", "/certs/server.crt")) != 1 ||
      SSL_CTX_use_PrivateKey_file(context,
                                  setting("TLS_KEY", "/certs/server.key"),
                                  SSL_FILETYPE_PEM) != 1 ||
      SSL_CTX_check_private_key(context) != 1) {
    ERR_print_errors_fp(stderr);
    exit(2);
  }
  SSL_CTX_set_mode(context, SSL_MODE_RELEASE_BUFFERS);
  SSL_CTX_set_alpn_select_cb(
      context,
      [](SSL *, const unsigned char **out, unsigned char *len,
         const unsigned char *in, unsigned int size, void *) -> int {
        static const unsigned char allowed[] = "\x08http/1.1";
        unsigned char *selected = nullptr;
        if (SSL_select_next_proto(&selected, len, allowed, sizeof(allowed) - 1,
                                  in, size) != OPENSSL_NPN_NEGOTIATED)
          return SSL_TLSEXT_ERR_NOACK;
        *out = selected;
        return SSL_TLSEXT_ERR_OK;
      },
      nullptr);
  dataset = yyjson_read_file(setting("DATASET", "/data/dataset.json"), 0,
                             nullptr, nullptr);
  if (!dataset || !yyjson_is_arr(yyjson_doc_get_root(dataset))) {
    fprintf(stderr, "Missing or invalid dataset\n");
    exit(2);
  }
}
