package com.httparena;

import io.github.wycst.wast.json.JSONInstance;
import io.github.wycst.wast.json.exceptions.JSONException;
import io.github.wycst.wast.json.options.ReadOption;
import io.github.wycst.wastnet.http.HttpMethod;
import io.github.wycst.wastnet.http.HttpRequest;
import io.github.wycst.wastnet.http.HttpResponse;
import io.github.wycst.wastnet.http.annotation.Endpoint;
import io.github.wycst.wastnet.http.annotation.PathParam;
import io.github.wycst.wastnet.http.annotation.RequestParam;
import io.github.wycst.wastnet.http.annotation.RestController;

import java.io.IOException;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/** {@code GET /json/{count}?m={multiplier}} - serialized per request by the JSON converter. */
@RestController
public class JsonController {

    private static final JSONInstance JSON_INSTANCE = new JSONInstance().useSWAR();

    @Endpoint("/json/{count}")
    public Object json(@PathParam("count") int count,
                       @RequestParam(value = "m", required = false, defaultValue = "1") int m) {
        List<JsonResult.Item> source = Dataset.items();
        int n = count < 0 ? 0 : Math.min(count, source.size());

        List<JsonResult.Item> items = new ArrayList<JsonResult.Item>(n);
        for (int i = 0; i < n; i++) {
            JsonResult.Item src = source.get(i);
            JsonResult.Item item = new JsonResult.Item();
            item.id = src.id;
            item.name = src.name;
            item.category = src.category;
            item.price = src.price;
            item.quantity = src.quantity;
            item.active = src.active;
            item.tags = src.tags;
            item.rating = src.rating;
            item.total = src.price * src.quantity * (long) m;
            items.add(item);
        }

        return new JsonResult(items, n);
    }

    /** {@code POST /json?k=N} - json profile: parse the posted document into a wast dynamic tree,
     * reorder every array by k (reversed, then rotated right by k), serialize it back. */
    @Endpoint(value = "/json", allowMethods = {HttpMethod.POST})
    public Object roundTrip(HttpRequest request, HttpResponse response,
                            @RequestParam(value = "k", required = false, defaultValue = "0") int k) throws IOException {
        byte[] body = request.isStream()
                ? request.bodyStream().readAllBytes()
                : request.getBodyData();
        try {
            Object tree = JSON_INSTANCE.parse(body, ReadOption.StrictMode, ReadOption.DisableCacheMapKey);
            reorderArrays(tree, k);
            return tree;
        } catch (JSONException e) {
            response.status(400);
            return null;
        }
    }

    @SuppressWarnings("unchecked")
    private static void reorderArrays(Object v, int k) {
        if (v instanceof List) {
            List<Object> l = (List<Object>) v;
            int n = l.size();
            for (int i = 0; i < n; i++) {
                reorderArrays(l.get(i), k);
            }
            // reversed, then rotated right by k % n, all in place (no temp lists)
            reverse(l, 0, n);
            int s = n > 1 ? k % n : 0;
            if (s != 0) {
                int m = n - s;
                reverse(l, m, n);
                reverse(l, 0, m);
                reverse(l, 0, n);
            }
        } else if (v instanceof Map) {
            for (Object x : ((Map<String, Object>) v).values()) {
                reorderArrays(x, k);
            }
        }
    }

    private static void reverse(List<Object> l, int from, int to) {
        for (int i = from, j = to - 1; i < j; i++, j--) {
            Object t = l.set(i, l.get(j));
            l.set(j, t);
        }
    }
}
