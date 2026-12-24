package com.httparena;

import io.github.wycst.wastnet.http.HttpMethod;
import io.github.wycst.wastnet.http.HttpRequest;
import io.github.wycst.wastnet.http.HttpResponse;
import io.github.wycst.wastnet.http.annotation.Endpoint;
import io.github.wycst.wastnet.http.annotation.Controller;

import java.io.IOException;

/** {@code /echo} — returns the request body verbatim (8gbit profile; GET accepted
 * so the compliance absolute-form probe, which sends GET, gets a 2xx empty echo). */
@Controller
public class EchoController {

    @Endpoint(value = "/echo", allowMethods = {HttpMethod.POST, HttpMethod.GET, HttpMethod.HEAD})
    public void echo(HttpRequest request, HttpResponse response) throws IOException {
        byte[] body = request.isStream()
                ? request.bodyStream().readAllBytes()
                : request.getBodyData();
        response.contentType("application/octet-stream").body(body);
    }
}
