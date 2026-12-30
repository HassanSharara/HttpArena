package com.httparena;

import benchmark.Benchmark.SumReply;
import benchmark.Benchmark.SumRequest;
import com.google.protobuf.InvalidProtocolBufferException;
import com.google.protobuf.MessageLite;
import com.google.protobuf.Parser;
import io.github.wycst.wastnet.http.HTTPServer;
import io.github.wycst.wastnet.http.HttpOptions;
import io.github.wycst.wastnet.http.annotation.AnnotationRouterHandler;
import io.github.wycst.wastnet.http.h2.grpc.Marshaller;
import io.github.wycst.wastnet.http.handler.HttpResourceRoute;
import io.github.wycst.wastnet.socket.conf.SocketOptions;
import io.github.wycst.wastnet.socket.tcp.NioConfig;

/**
 * HttpArena entry point.
 * <p>
 * One {@link AnnotationRouterHandler} is shared by four listeners so every protocol
 * serves the same controllers:
 * <ul>
 *   <li>8080 - HTTP/1.1 plaintext (+ WebSocket upgrade)</li>
 *   <li>8081 - HTTP/1.1 over TLS, no ALPN advertised</li>
 *   <li>8082 - HTTP/2 cleartext, prior-knowledge</li>
 *   <li>8443 - HTTP/2 over TLS, ALPN {@code h2}</li>
 * </ul>
 * Each listener gets its own {@link NioConfig}: the application-protocol list lives on
 * the config, so a shared instance would let the last listener's ALPN overwrite the
 * others'. Only one port carries load at a time, so each one keeps a full worker pool.
 */
public final class Main {
 
    // Just triggering Docker rebuild for each modification (pulling remote snapshots in real-time)
    static final String version = "6";

    private static final String CERT_FILE = "/certs/server.crt";
    private static final String KEY_FILE = "/certs/server.key";
    private static final String STATIC_DIR = "/data/static";

    public static void main(String[] args) {
        AnnotationRouterHandler router = new AnnotationRouterHandler()
                .messageConverter(new JsonMessageConverter())
                .grpcEnabled(true)
                // Must precede scanPackages: the unary routes capture the reply marshaller at build time.
                .grpcMarshaller(SumRequest.class, protoMarshaller(SumRequest.parser()))
                .grpcMarshaller(SumReply.class, protoMarshaller(SumReply.parser()))
                .scanPackages("com.httparena");

        // Static files go through the framework's own resource handler.
        // Using WatchService to sense file changes instead of using stat calls
        router.resource(new HttpResourceRoute("/static", STATIC_DIR).watchEnabled(true));

        NioConfig h1 = config().option(HttpOptions.GZIP, true); // "json-comp" needs HttpOptions.GZIP to be enabled
        HTTPServer.of(8080, h1)
                .h2c()
                .requestHandler(router)
                .start();

        NioConfig h1Tls = config();
        HTTPServer.of(8081, h1Tls)
                .pemSSL(CERT_FILE, KEY_FILE)
                .requestHandler(router)
                .start();

        NioConfig h2c = config();
        HTTPServer.of(8082, h2c)
                .h2c()
                .requestHandler(router)
                .start();

        NioConfig h2 = config();
        HTTPServer.of(8443, h2)
                .pemSSL(CERT_FILE, KEY_FILE)
                .h2()
                .requestHandler(router)
                .start();
    }

    private static <T extends MessageLite> Marshaller<T> protoMarshaller(Parser<T> parser) {
        return new Marshaller<T>() {
            @Override
            public byte[] toByteArray(T value) {
                return value.toByteArray();
            }

            @Override
            public T parse(byte[] data) {
                try {
                    return parser.parseFrom(data);
                } catch (InvalidProtocolBufferException e) {
                    throw new IllegalArgumentException("malformed protobuf message", e);
                }
            }
        };
    }

    private static NioConfig config() {
        return new NioConfig().testMode().soReusePort(true); // testMode includes HTTP/1.1 pipelining
    }
}
