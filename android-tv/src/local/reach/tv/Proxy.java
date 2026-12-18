package local.reach.tv;

import java.io.ByteArrayInputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.security.KeyStore;
import java.security.cert.CertPathValidatorException;
import java.security.cert.CertificateFactory;
import java.security.cert.X509Certificate;
import javax.net.ssl.SSLContext;
import javax.net.ssl.SSLHandshakeException;
import javax.net.ssl.SSLSocket;
import javax.net.ssl.TrustManagerFactory;

/**
 * Carries the page's connections to the Mac. The page loads from this app's own address (127.0.0.1),
 * which browsers count as secure, and every connection goes on to the Mac over TLS that is accepted
 * only if the Mac's certificate was signed by that Mac's own Reach certificate authority, saved the
 * first time this TV connected. No certificate has to be installed on the TV, and it works the same
 * at any address the Mac has: home Wi-Fi or Tailscale.
 *
 * Plain Java (no Android classes), so it can be tested on a computer.
 */
public final class Proxy {
    public enum Problem { NONE, UNREACHABLE, WRONG_CERTIFICATE }

    private static Proxy current;

    /** Starts (or keeps) the proxy for this Mac and stops any other. Returns the local port. */
    public static synchronized int start(String host, int port, byte[] caDER, int localPort) throws Exception {
        if (current != null && current.matches(host, port, caDER, localPort) && !current.server.isClosed()) return localPort;
        if (current != null) current.stop();
        current = new Proxy(host, port, caDER, localPort);
        return localPort;
    }

    public static synchronized Problem lastProblem() { return current == null ? Problem.NONE : current.problem; }

    public static synchronized void stopAll() { if (current != null) { current.stop(); current = null; } }

    private final String host;
    private final int port;
    private final byte[] ca;
    private final int localPort;
    private final ServerSocket server;
    private final SSLContext tls;
    private volatile Problem problem = Problem.NONE;

    private Proxy(String host, int port, byte[] caDER, int localPort) throws Exception {
        this.host = host;
        this.port = port;
        this.ca = caDER;
        this.localPort = localPort;
        this.tls = trusting(caDER);
        server = new ServerSocket();
        server.setReuseAddress(true);
        // Only this device can connect: the loopback address isn't reachable from the network.
        server.bind(new InetSocketAddress(InetAddress.getByName("127.0.0.1"), localPort), 50);
        Thread t = new Thread(this::acceptLoop, "reach-proxy");
        t.setDaemon(true);
        t.start();
    }

    /** TLS that trusts this one certificate authority and nothing else. */
    static SSLContext trusting(byte[] caDER) throws Exception {
        X509Certificate cert = (X509Certificate) CertificateFactory.getInstance("X.509")
                .generateCertificate(new ByteArrayInputStream(caDER));
        KeyStore ks = KeyStore.getInstance(KeyStore.getDefaultType());
        ks.load(null, null);
        ks.setCertificateEntry("reach-ca", cert);
        TrustManagerFactory tmf = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm());
        tmf.init(ks);
        SSLContext ctx = SSLContext.getInstance("TLS");
        ctx.init(null, tmf.getTrustManagers(), null);
        return ctx;
    }

    private boolean matches(String h, int p, byte[] c, int lp) {
        return host.equals(h) && port == p && lp == localPort && java.util.Arrays.equals(ca, c);
    }

    private void stop() {
        try { server.close(); } catch (Exception ignored) {}
    }

    private void acceptLoop() {
        while (!server.isClosed()) {
            try {
                Socket client = server.accept();
                Thread t = new Thread(() -> serve(client), "reach-conn");
                t.setDaemon(true);
                t.start();
            } catch (Exception e) {
                if (server.isClosed()) return;
            }
        }
    }

    private void serve(Socket client) {
        SSLSocket mac = null;
        try {
            client.setTcpNoDelay(true);
            Socket raw = new Socket();
            raw.connect(new InetSocketAddress(host, port), 6000);
            raw.setTcpNoDelay(true);
            mac = (SSLSocket) tls.getSocketFactory().createSocket(raw, host, port, true);
            mac.setSoTimeout(10000);
            mac.startHandshake();
            mac.setSoTimeout(0);
            problem = Problem.NONE;
        } catch (SSLHandshakeException e) {
            problem = isTrustFailure(e) ? Problem.WRONG_CERTIFICATE : Problem.UNREACHABLE;
            close(client); close(mac);
            return;
        } catch (Exception e) {
            problem = Problem.UNREACHABLE;
            close(client); close(mac);
            return;
        }
        final SSLSocket m = mac;
        Thread up = new Thread(() -> pump(client, m), "reach-up");
        up.setDaemon(true);
        up.start();
        pump(m, client);
    }

    private static boolean isTrustFailure(Throwable e) {
        for (Throwable c = e; c != null; c = c.getCause()) {
            if (c instanceof CertPathValidatorException) return true;
            String msg = String.valueOf(c.getMessage());
            if (msg.contains("Trust anchor") || msg.contains("PKIX") || msg.contains("certification path")) return true;
        }
        return false;
    }

    /** Copies one direction until either side closes, then closes both. */
    private static void pump(Socket from, Socket to) {
        byte[] buf = new byte[32 * 1024];
        try {
            InputStream in = from.getInputStream();
            OutputStream out = to.getOutputStream();
            int n;
            while ((n = in.read(buf)) >= 0) {
                out.write(buf, 0, n);
                out.flush();
            }
        } catch (Exception ignored) {
        } finally {
            close(from); close(to);
        }
    }

    private static void close(Socket s) {
        if (s != null) try { s.close(); } catch (Exception ignored) {}
    }
}
