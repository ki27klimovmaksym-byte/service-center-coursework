import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;

import java.io.IOException;
import java.net.URI;
import java.net.URLEncoder;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.Base64;

final class ServiceApi {
    private final HttpClient http = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(4)).build();
    private final String base = "http://127.0.0.1:" + System.getenv().getOrDefault("SERVICE_CENTER_API_PORT", "58000");
    private final String authorization;

    ServiceApi(String login, char[] password) {
        byte[] bytes = (login + ":" + new String(password)).getBytes(StandardCharsets.UTF_8);
        authorization = "Basic " + Base64.getEncoder().encodeToString(bytes);
        java.util.Arrays.fill(bytes, (byte) 0);
    }

    private JsonElement request(String method, String path, JsonObject data) throws IOException, InterruptedException {
        HttpRequest.Builder request = HttpRequest.newBuilder(URI.create(base + "/api/" + path))
                .timeout(Duration.ofSeconds(20)).header("Authorization", authorization);
        if (data != null) {
            request.header("Content-Type", "application/json");
        }
        request.method(method, data == null ? HttpRequest.BodyPublishers.noBody()
                : HttpRequest.BodyPublishers.ofString(data.toString()));
        HttpResponse<String> reply;
        try {
            reply = http.send(request.build(), HttpResponse.BodyHandlers.ofString(StandardCharsets.UTF_8));
        } catch (IOException error) {
            throw new IOException("Немає зв’язку з API сервісного центру. Перевірте Docker і запустіть make api.", error);
        }
        JsonElement json = JsonParser.parseString(reply.body());
        if (reply.statusCode() / 100 != 2) {
            String message = "HTTP " + reply.statusCode();
            if (json.isJsonObject()) {
                JsonObject error = json.getAsJsonObject();
                JsonElement detail = error.has("message") ? error.get("message") : error.get("detail");
                if (detail != null) message += " · " + (detail.isJsonPrimitive() ? detail.getAsString() : detail);
                if (error.has("sqlstate") && !error.get("sqlstate").isJsonNull())
                    message += " [" + error.get("sqlstate").getAsString() + "]";
            }
            throw new IOException(message);
        }
        return json;
    }

    String role() throws Exception {
        return request("GET", "me", null).getAsJsonObject().get("role").getAsString();
    }

    JsonArray orders(String serial, String status) throws Exception {
        String query = status.isEmpty() ? "" : "status=" + status;
        if (!serial.isBlank()) query += (query.isEmpty() ? "" : "&") + "serial_number=" +
                URLEncoder.encode(serial.trim(), StandardCharsets.UTF_8);
        return request("GET", "orders?" + query, null).getAsJsonArray();
    }

    JsonObject catalogs() throws Exception { return request("GET", "catalogs", null).getAsJsonObject(); }
    JsonObject order(long id) throws Exception { return request("GET", "orders/" + id, null).getAsJsonObject(); }

    long create(long device, long client, String complaint) throws Exception {
        JsonObject body = new JsonObject();
        body.addProperty("device_id", device);
        body.addProperty("client_id", client);
        body.addProperty("complaint", complaint);
        return request("POST", "orders", body).getAsJsonObject().get("id").getAsLong();
    }

    void change(long id, int version, String next) throws Exception {
        JsonObject body = new JsonObject();
        body.addProperty("expected_version", version);
        body.addProperty("status", next);
        request("PATCH", "orders/" + id + "/status", body);
    }
}
