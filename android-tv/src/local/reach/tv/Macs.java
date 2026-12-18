package local.reach.tv;

import android.content.Context;
import android.content.SharedPreferences;
import android.util.Base64;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.security.MessageDigest;
import java.security.cert.CertificateFactory;
import java.security.cert.X509Certificate;
import java.util.ArrayList;
import java.util.List;
import org.json.JSONArray;
import org.json.JSONObject;

/** The Macs this TV has connected to, and fetching a new one's details from its setup page. */
final class Macs {
    static final class Mac {
        String id;          // SHA-256 of the Mac's Reach certificate authority: the Mac's identity
        String name;
        String host;
        int httpsPort;
        int setupPort;
        int localPort;      // each Mac gets its own local address, so each keeps its own pairing
        byte[] ca;
        long lastUsed;

        String label() { return name + "  ·  " + host; }
    }

    private static final String PREFS = "reach";
    private static final int FIRST_LOCAL_PORT = 28781;

    static List<Mac> load(Context c) {
        List<Mac> out = new ArrayList<>();
        try {
            JSONArray a = new JSONArray(prefs(c).getString("macs", "[]"));
            for (int i = 0; i < a.length(); i++) {
                JSONObject o = a.getJSONObject(i);
                Mac m = new Mac();
                m.id = o.getString("id");
                m.name = o.getString("name");
                m.host = o.getString("host");
                m.httpsPort = o.getInt("httpsPort");
                m.setupPort = o.getInt("setupPort");
                m.localPort = o.getInt("localPort");
                m.ca = Base64.decode(o.getString("ca"), Base64.NO_WRAP);
                m.lastUsed = o.optLong("lastUsed");
                out.add(m);
            }
        } catch (Exception ignored) {}
        out.sort((x, y) -> Long.compare(y.lastUsed, x.lastUsed));
        return out;
    }

    static void save(Context c, List<Mac> macs) {
        JSONArray a = new JSONArray();
        try {
            for (Mac m : macs) {
                JSONObject o = new JSONObject();
                o.put("id", m.id).put("name", m.name).put("host", m.host)
                        .put("httpsPort", m.httpsPort).put("setupPort", m.setupPort).put("localPort", m.localPort)
                        .put("ca", Base64.encodeToString(m.ca, Base64.NO_WRAP)).put("lastUsed", m.lastUsed);
                a.put(o);
            }
        } catch (Exception ignored) {}
        prefs(c).edit().putString("macs", a.toString()).apply();
    }

    static Mac byId(Context c, String id) {
        for (Mac m : load(c)) if (m.id.equals(id)) return m;
        return null;
    }

    /** Adds the Mac, or updates the saved one with the same identity (its address may have changed). */
    static Mac remember(Context c, Mac fresh) {
        List<Mac> all = load(c);
        int used = FIRST_LOCAL_PORT - 1;
        for (Mac m : all) {
            if (m.id.equals(fresh.id)) {
                m.name = fresh.name; m.host = fresh.host; m.httpsPort = fresh.httpsPort; m.setupPort = fresh.setupPort;
                save(c, all);
                return m;
            }
            used = Math.max(used, m.localPort);
        }
        fresh.localPort = used + 1;
        all.add(fresh);
        save(c, all);
        return fresh;
    }

    static void touch(Context c, String id) {
        List<Mac> all = load(c);
        for (Mac m : all) if (m.id.equals(id)) m.lastUsed = System.currentTimeMillis();
        save(c, all);
    }

    static void forget(Context c, String id) {
        List<Mac> all = load(c);
        all.removeIf(m -> m.id.equals(id));
        save(c, all);
    }

    private static SharedPreferences prefs(Context c) { return c.getSharedPreferences(PREFS, Context.MODE_PRIVATE); }

    // ---- Fetching a Mac's details (call off the main thread) ----

    /** Asks Reach's setup page for the Mac's name, its secure port and its certificate authority. */
    static Mac fetch(String host, int setupPort) throws Exception {
        String base = "http://" + bracket(host) + ":" + setupPort;
        JSONObject info = new JSONObject(new String(get(base + "/setup-info", 64 * 1024), "UTF-8"));
        byte[] der = get(base + "/reach-ca.crt", 64 * 1024);
        X509Certificate cert = (X509Certificate) CertificateFactory.getInstance("X.509")
                .generateCertificate(new ByteArrayInputStream(der));
        if (cert.getBasicConstraints() < 0) throw new Exception("not a certificate authority");
        Mac m = new Mac();
        m.id = sha256(der);
        m.name = info.optString("mac", "Mac");
        m.host = host;
        m.httpsPort = info.getInt("httpsPort");
        m.setupPort = setupPort;
        m.ca = der;
        return m;
    }

    static byte[] get(String url, int max) throws Exception {
        HttpURLConnection c = (HttpURLConnection) new URL(url).openConnection();
        c.setConnectTimeout(5000);
        c.setReadTimeout(8000);
        c.setInstanceFollowRedirects(false);
        try {
            if (c.getResponseCode() != 200) throw new Exception("HTTP " + c.getResponseCode());
            InputStream in = c.getInputStream();
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            byte[] buf = new byte[8192];
            int n;
            while ((n = in.read(buf)) >= 0) {
                out.write(buf, 0, n);
                if (out.size() > max) throw new Exception("too large");
            }
            return out.toByteArray();
        } finally {
            c.disconnect();
        }
    }

    static String bracket(String host) { return host.contains(":") ? "[" + host + "]" : host; }

    static String sha256(byte[] b) throws Exception {
        StringBuilder s = new StringBuilder();
        for (byte x : MessageDigest.getInstance("SHA-256").digest(b)) s.append(String.format("%02x", x));
        return s.toString();
    }
}
