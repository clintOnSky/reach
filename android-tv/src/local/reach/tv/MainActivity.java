package local.reach.tv;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.Intent;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.StateListDrawable;
import android.net.nsd.NsdManager;
import android.net.nsd.NsdServiceInfo;
import android.os.Build;
import android.os.Bundle;
import android.text.InputType;
import android.view.Gravity;
import android.view.View;
import android.view.inputmethod.EditorInfo;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.util.ArrayDeque;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import org.json.JSONArray;
import org.json.JSONObject;

/** Picks a Mac: the ones connected before, the ones Reach finds on this network, or one typed in. */
public class MainActivity extends Activity {
    private static final int OPEN_MAC = 1;
    static final String RESULT_PROBLEM = "problem";
    static final String RESULT_MAC = "mac";

    private LinearLayout savedBox, foundBox;
    private TextView status, foundTitle, update;
    private NsdManager nsd;
    private NsdManager.DiscoveryListener discovery;
    private final Map<String, String[]> found = new LinkedHashMap<>();   // service name -> {host, httpsPort}
    private final ArrayDeque<NsdServiceInfo> toResolve = new ArrayDeque<>();
    private boolean resolving;
    private boolean busy;

    @Override protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        buildUI();
        checkForUpdate();
        // Opening the app goes straight to the Mac used last; Back from there comes here.
        if (saved == null) {
            List<Macs.Mac> macs = Macs.load(this);
            if (!macs.isEmpty()) open(macs.get(0));
        }
    }

    @Override protected void onResume() {
        super.onResume();
        showSaved();
        startDiscovery();
    }

    @Override protected void onPause() {
        super.onPause();
        stopDiscovery();
    }

    // ---- Screen ----

    private int dp(int v) { return Math.round(v * getResources().getDisplayMetrics().density); }

    private void buildUI() {
        ScrollView scroll = new ScrollView(this);
        scroll.setBackgroundColor(Color.rgb(16, 17, 20));
        scroll.setFillViewport(true);
        LinearLayout col = new LinearLayout(this);
        col.setOrientation(LinearLayout.VERTICAL);
        col.setPadding(dp(64), dp(40), dp(64), dp(40));
        scroll.addView(col);

        TextView title = text("Reach TV", 30, Color.WHITE);
        title.setTypeface(Typeface.DEFAULT_BOLD);
        col.addView(title);
        status = text("Your Mac's screen on this TV. Reach has to be running on the Mac.", 15, Color.rgb(170, 174, 182));
        status.setPadding(0, dp(6), 0, dp(18));
        col.addView(status);

        col.addView(section("Your Macs"));
        savedBox = new LinearLayout(this);
        savedBox.setOrientation(LinearLayout.VERTICAL);
        col.addView(savedBox);

        foundTitle = section("On this network");
        col.addView(foundTitle);
        foundBox = new LinearLayout(this);
        foundBox.setOrientation(LinearLayout.VERTICAL);
        col.addView(foundBox);

        col.addView(section("Not listed?"));
        Button type = button("Type the Mac's address", v -> askAddress());
        col.addView(type);
        TextView tip = text("Use the address shown in Reach's menu on the Mac. Over Tailscale, use the Mac's Tailscale address (100.…); "
                + "the TV needs the Tailscale app too.", 14, Color.rgb(140, 144, 152));
        tip.setPadding(0, dp(6), 0, 0);
        col.addView(tip);

        update = text("", 15, Color.rgb(255, 214, 102));
        update.setPadding(0, dp(24), 0, 0);
        update.setVisibility(View.GONE);
        col.addView(update);

        setContentView(scroll);
    }

    private TextView text(String s, int sp, int color) {
        TextView t = new TextView(this);
        t.setText(s);
        t.setTextSize(sp);
        t.setTextColor(color);
        return t;
    }

    private TextView section(String s) {
        TextView t = text(s.toUpperCase(), 13, Color.rgb(120, 124, 132));
        t.setLetterSpacing(0.08f);
        t.setPadding(0, dp(20), 0, dp(8));
        return t;
    }

    private Button button(String label, View.OnClickListener onClick) {
        Button b = new Button(this);
        b.setText(label);
        b.setAllCaps(false);
        b.setTextSize(18);
        b.setTextColor(Color.WHITE);
        b.setGravity(Gravity.CENTER_VERTICAL | Gravity.START);
        b.setPadding(dp(20), dp(12), dp(20), dp(12));
        StateListDrawable bg = new StateListDrawable();
        bg.addState(new int[]{android.R.attr.state_focused}, rounded(Color.rgb(46, 110, 250)));
        bg.addState(new int[]{android.R.attr.state_pressed}, rounded(Color.rgb(46, 110, 250)));
        bg.addState(new int[]{}, rounded(Color.rgb(38, 40, 46)));
        b.setBackground(bg);
        b.setStateListAnimator(null);
        b.setOnClickListener(onClick);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        lp.bottomMargin = dp(8);
        b.setLayoutParams(lp);
        return b;
    }

    private GradientDrawable rounded(int color) {
        GradientDrawable d = new GradientDrawable();
        d.setColor(color);
        d.setCornerRadius(dp(12));
        return d;
    }

    private void say(String s) { status.setText(s); }

    private void showSaved() {
        savedBox.removeAllViews();
        List<Macs.Mac> macs = Macs.load(this);
        if (macs.isEmpty()) {
            savedBox.addView(text("None yet. Pick your Mac below.", 15, Color.rgb(140, 144, 152)));
        }
        for (Macs.Mac m : macs) {
            Button b = button(m.label(), v -> open(m));
            b.setOnLongClickListener(v -> { askForget(m); return true; });
            savedBox.addView(b);
        }
        if (!macs.isEmpty()) {
            TextView hint = text("Hold OK on a Mac to forget it.", 13, Color.rgb(110, 114, 122));
            savedBox.addView(hint);
        }
        showFound();
        if (savedBox.getChildCount() > 0 && getCurrentFocus() == null) savedBox.getChildAt(0).requestFocus();
    }

    private void showFound() {
        foundBox.removeAllViews();
        List<Macs.Mac> macs = Macs.load(this);
        int shown = 0;
        for (Map.Entry<String, String[]> e : found.entrySet()) {
            String name = e.getKey(), host = e.getValue()[0];
            boolean known = false;
            for (Macs.Mac m : macs) if (m.host.equals(host)) known = true;
            if (known) continue;
            int https = Integer.parseInt(e.getValue()[1]);
            foundBox.addView(button(name + "  ·  " + host, v -> connectNew(host, https - 1, 8780)));
            shown++;
        }
        if (shown == 0) foundBox.addView(text(discovery == null ? "" : "Looking for Macs running Reach…", 15, Color.rgb(140, 144, 152)));
    }

    // ---- Opening a Mac ----

    private void open(Macs.Mac m) {
        Macs.touch(this, m.id);
        Intent i = new Intent(this, WebActivity.class).putExtra(WebActivity.EXTRA_MAC, m.id);
        startActivityForResult(i, OPEN_MAC);
    }

    @Override protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request, result, data);
        if (request != OPEN_MAC || data == null) return;
        String problem = data.getStringExtra(RESULT_PROBLEM);
        Macs.Mac m = Macs.byId(this, data.getStringExtra(RESULT_MAC));
        if (problem == null || m == null) return;
        if (problem.equals(Proxy.Problem.WRONG_CERTIFICATE.name())) {
            new AlertDialog.Builder(this)
                    .setTitle(m.name + " has a new certificate")
                    .setMessage("Reach on " + m.name + " is using a different certificate from the one this TV saved. "
                            + "That happens if Reach's settings were reset. If you did that, connect again to use the new one. "
                            + "If you didn't, something else may be pretending to be your Mac.")
                    .setPositiveButton("Connect again", (d, w) -> { Macs.forget(this, m.id); connectNew(m.host, m.setupPort, 8780); })
                    .setNegativeButton("Cancel", null)
                    .show();
        } else {
            say("Couldn't reach " + m.name + " at " + m.host + ". Check that Reach is running on the Mac and that both are on the same network "
                    + "(or both on Tailscale). If the Mac's address changed, pick it under On this network.");
        }
    }

    /** Fetches a Mac's details from Reach's setup page, saves it and opens it. */
    private void connectNew(String host, int setupPort, int fallbackPort) {
        if (busy) return;
        busy = true;
        say("Connecting to " + host + "…");
        new Thread(() -> {
            Macs.Mac fresh = null;
            try { fresh = Macs.fetch(host, setupPort); } catch (Exception e) {
                if (fallbackPort != setupPort) try { fresh = Macs.fetch(host, fallbackPort); } catch (Exception ignored) {}
            }
            Macs.Mac done = fresh;
            runOnUiThread(() -> {
                busy = false;
                if (done == null) {
                    say("Couldn't find Reach at " + host + ". Check the address in Reach's menu on the Mac, and that Reach is running.");
                    return;
                }
                Macs.Mac m = Macs.remember(this, done);
                showSaved();
                say("Your Mac's screen on this TV. Reach has to be running on the Mac.");
                open(m);
            });
        }).start();
    }

    private void askAddress() {
        EditText field = new EditText(this);
        field.setHint("e.g. 192.168.1.20 or 100.101.102.103");
        field.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_URI);
        field.setImeOptions(EditorInfo.IME_ACTION_GO);
        field.setSingleLine(true);
        AlertDialog d = new AlertDialog.Builder(this)
                .setTitle("The Mac's address")
                .setView(field)
                .setPositiveButton("Connect", (x, w) -> typed(field.getText().toString()))
                .setNegativeButton("Cancel", null)
                .create();
        field.setOnEditorActionListener((v, action, e) -> { d.dismiss(); typed(field.getText().toString()); return true; });
        d.show();
        field.requestFocus();
    }

    /** "192.168.1.20", "http://192.168.1.20:8780/#c=…" or "my-mac.tail1234.ts.net:8781" all work. */
    private void typed(String raw) {
        String s = raw.trim().replaceFirst("^[a-zA-Z]+://", "");
        int cut = s.indexOf('/'); if (cut >= 0) s = s.substring(0, cut);
        cut = s.indexOf('#'); if (cut >= 0) s = s.substring(0, cut);
        int port = 8780;
        if (s.startsWith("[")) {
            int end = s.indexOf(']');
            if (end > 0) {
                String rest = s.substring(end + 1);
                if (rest.startsWith(":")) port = parsePort(rest.substring(1), port);
                s = s.substring(1, end);
            }
        } else if (s.indexOf(':') == s.lastIndexOf(':') && s.contains(":")) {
            port = parsePort(s.substring(s.indexOf(':') + 1), port);
            s = s.substring(0, s.indexOf(':'));
        }
        if (s.isEmpty()) return;
        // The secure port was typed: the setup page is the one before it.
        if (port != 8780 && port % 10 == 1) port -= 1;
        connectNew(s, port, 8780);
    }

    private static int parsePort(String s, int fallback) {
        try { int p = Integer.parseInt(s.trim()); return p > 0 && p < 65536 ? p : fallback; } catch (Exception e) { return fallback; }
    }

    private void askForget(Macs.Mac m) {
        new AlertDialog.Builder(this)
                .setTitle("Forget " + m.name + "?")
                .setMessage("To use it again, pick it from the list or type its address, then enter the code from Reach's menu.")
                .setPositiveButton("Forget", (d, w) -> { Macs.forget(this, m.id); showSaved(); })
                .setNegativeButton("Cancel", null)
                .show();
    }

    // ---- Finding Macs on the network (Bonjour) ----

    private void startDiscovery() {
        if (discovery != null) return;
        nsd = (NsdManager) getSystemService(NSD_SERVICE);
        if (nsd == null) return;
        discovery = new NsdManager.DiscoveryListener() {
            @Override public void onDiscoveryStarted(String type) {}
            @Override public void onDiscoveryStopped(String type) {}
            @Override public void onStartDiscoveryFailed(String type, int code) {}
            @Override public void onStopDiscoveryFailed(String type, int code) {}
            @Override public void onServiceFound(NsdServiceInfo info) { runOnUiThread(() -> { toResolve.add(info); resolveNext(); }); }
            @Override public void onServiceLost(NsdServiceInfo info) {
                runOnUiThread(() -> { found.remove(info.getServiceName()); showFound(); });
            }
        };
        try {
            nsd.discoverServices("_reach._tcp", NsdManager.PROTOCOL_DNS_SD, discovery);
        } catch (Exception e) {
            discovery = null;
        }
        showFound();
    }

    private void stopDiscovery() {
        if (discovery == null || nsd == null) return;
        try { nsd.stopServiceDiscovery(discovery); } catch (Exception ignored) {}
        discovery = null;
        toResolve.clear();
    }

    // Older Androids resolve one service at a time.
    @SuppressWarnings("deprecation")
    private void resolveNext() {
        if (resolving || toResolve.isEmpty() || nsd == null) return;
        resolving = true;
        NsdServiceInfo next = toResolve.poll();
        try {
            nsd.resolveService(next, new NsdManager.ResolveListener() {
                @Override public void onResolveFailed(NsdServiceInfo info, int code) {
                    runOnUiThread(() -> { resolving = false; resolveNext(); });
                }
                @Override public void onServiceResolved(NsdServiceInfo info) {
                    String host = pickAddress(info);
                    runOnUiThread(() -> {
                        resolving = false;
                        if (host != null) {
                            found.put(info.getServiceName(), new String[]{host, String.valueOf(info.getPort())});
                            refreshSavedAddress(info.getServiceName(), host, info.getPort());
                            showFound();
                        }
                        resolveNext();
                    });
                }
            });
        } catch (Exception e) {
            resolving = false;
        }
    }

    @SuppressWarnings("deprecation")
    private static String pickAddress(NsdServiceInfo info) {
        List<InetAddress> all = null;
        if (Build.VERSION.SDK_INT >= 34) all = info.getHostAddresses();
        if (all != null) for (InetAddress a : all) if (a instanceof Inet4Address) return a.getHostAddress();
        InetAddress a = info.getHost();
        if (a instanceof Inet4Address) return a.getHostAddress();
        if (all != null && !all.isEmpty()) a = all.get(0);
        if (a == null) return null;
        String s = a.getHostAddress();
        int pct = s.indexOf('%');
        return pct >= 0 ? null : s;   // a link-local address needs an interface name, which won't survive in a URL
    }

    /** A saved Mac with the same name found at a new address: check it's the same Mac, then save the new address. */
    private void refreshSavedAddress(String name, String host, int httpsPort) {
        for (Macs.Mac m : Macs.load(this)) {
            if (!m.name.equals(name) || m.host.equals(host)) continue;
            new Thread(() -> {
                try {
                    Macs.Mac fresh = Macs.fetch(host, httpsPort - 1);
                    if (fresh.id.equals(m.id)) {
                        Macs.remember(this, fresh);
                        runOnUiThread(this::showSaved);
                    }
                } catch (Exception ignored) {}
            }).start();
        }
    }

    // ---- Updates ----

    /** Says when a newer Reach TV is on GitHub. The download's label carries its version. */
    private void checkForUpdate() {
        new Thread(() -> {
            try {
                String mine = getPackageManager().getPackageInfo(getPackageName(), 0).versionName;
                JSONObject rel = new JSONObject(new String(
                        Macs.get("https://api.github.com/repos/clintOnSky/reach/releases/latest", 512 * 1024), "UTF-8"));
                JSONArray assets = rel.getJSONArray("assets");
                for (int i = 0; i < assets.length(); i++) {
                    JSONObject a = assets.getJSONObject(i);
                    if (!"ReachTV.apk".equals(a.optString("name"))) continue;
                    java.util.regex.Matcher v = java.util.regex.Pattern.compile("(\\d+\\.\\d+\\.\\d+)").matcher(a.optString("label"));
                    if (v.find() && newer(v.group(1), mine)) {
                        String latest = v.group(1);
                        runOnUiThread(() -> {
                            update.setText("Reach TV " + latest + " is out (you have " + mine + "). To update, open Downloader and enter:\n"
                                    + "github.com/clintOnSky/reach/releases/latest/download/ReachTV.apk");
                            update.setVisibility(View.VISIBLE);
                        });
                    }
                }
            } catch (Exception ignored) {}
        }).start();
    }

    static boolean newer(String a, String b) {
        String[] x = a.split("\\."), y = b.split("\\.");
        for (int i = 0; i < 3; i++) {
            int p = i < x.length ? Integer.parseInt(x[i]) : 0, q = i < y.length ? Integer.parseInt(y[i].replaceAll("\\D.*", "")) : 0;
            if (p != q) return p > q;
        }
        return false;
    }
}
