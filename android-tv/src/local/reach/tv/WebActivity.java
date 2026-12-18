package local.reach.tv;

import android.annotation.SuppressLint;
import android.app.Activity;
import android.app.UiModeManager;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.res.Configuration;
import android.graphics.Color;
import android.net.Uri;
import android.os.Bundle;
import android.view.KeyEvent;
import android.view.View;
import android.view.WindowManager;
import android.webkit.WebResourceError;
import android.webkit.WebResourceRequest;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;

/** Shows Reach's page for one Mac, full screen, with the remote's keys passed to it. */
public class WebActivity extends Activity {
    static final String EXTRA_MAC = "mac";

    private WebView web;
    private Macs.Mac mac;
    private String origin;
    private boolean finishing;

    @SuppressLint("SetJavaScriptEnabled")
    @Override protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        mac = Macs.byId(this, getIntent().getStringExtra(EXTRA_MAC));
        if (mac == null) { finish(); return; }
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);

        web = new WebView(this);
        web.setBackgroundColor(Color.BLACK);
        WebSettings s = web.getSettings();
        s.setJavaScriptEnabled(true);
        s.setDomStorageEnabled(true);
        s.setMediaPlaybackRequiresUserGesture(false);
        s.setAllowFileAccess(false);
        s.setAllowContentAccess(false);
        s.setSupportMultipleWindows(false);
        // The page switches to TV mode on a TV. On a phone or tablet it's the usual Reach.
        if (isTV()) s.setUserAgentString(s.getUserAgentString() + " AndroidTV ReachTV");
        web.setWebViewClient(new Client());
        setContentView(web);
        hideBars();

        origin = "http://127.0.0.1:" + mac.localPort;
        new Thread(() -> {
            try {
                Proxy.start(mac.host, mac.httpsPort, mac.ca, mac.localPort);
                runOnUiThread(() -> { if (web != null) web.loadUrl(origin + "/"); });
            } catch (Exception e) {
                runOnUiThread(() -> back(Proxy.Problem.UNREACHABLE));
            }
        }).start();
    }

    private boolean isTV() {
        UiModeManager ui = (UiModeManager) getSystemService(UI_MODE_SERVICE);
        if (ui != null && ui.getCurrentModeType() == Configuration.UI_MODE_TYPE_TELEVISION) return true;
        return !getPackageManager().hasSystemFeature(PackageManager.FEATURE_TOUCHSCREEN);
    }

    @SuppressWarnings("deprecation")
    private void hideBars() {
        getWindow().getDecorView().setSystemUiVisibility(View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY | View.SYSTEM_UI_FLAG_FULLSCREEN
                | View.SYSTEM_UI_FLAG_HIDE_NAVIGATION | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                | View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION | View.SYSTEM_UI_FLAG_LAYOUT_STABLE);
    }

    @Override public void onWindowFocusChanged(boolean focused) {
        super.onWindowFocusChanged(focused);
        if (focused) hideBars();
    }

    @Override protected void onPause() { super.onPause(); if (web != null) web.onPause(); }
    @Override protected void onResume() { super.onResume(); if (web != null) web.onResume(); }

    @Override protected void onDestroy() {
        if (web != null) { web.destroy(); web = null; }
        super.onDestroy();
    }

    /** Back to the list of Macs, saying what went wrong (if anything). */
    private void back(Proxy.Problem problem) {
        if (finishing) return;
        finishing = true;
        Intent data = new Intent().putExtra(MainActivity.RESULT_MAC, mac.id);
        if (problem != null && problem != Proxy.Problem.NONE) data.putExtra(MainActivity.RESULT_PROBLEM, problem.name());
        setResult(RESULT_OK, data);
        finish();
    }

    private class Client extends WebViewClient {
        @Override public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest req) {
            Uri u = req.getUrl();
            if (u.toString().startsWith(origin + "/")) return false;
            // Links out of Reach open in the TV's browser, if it has one.
            try { startActivity(new Intent(Intent.ACTION_VIEW, u)); } catch (Exception ignored) {}
            return true;
        }

        @Override public void onReceivedError(WebView view, WebResourceRequest req, WebResourceError err) {
            if (!req.isForMainFrame()) return;
            Proxy.Problem p = Proxy.lastProblem();
            back(p == Proxy.Problem.NONE ? Proxy.Problem.UNREACHABLE : p);
        }
    }

    // ---- The remote ----

    /** The remote's media buttons, as the key names the page understands. */
    private static String mediaKey(int code) {
        switch (code) {
            case KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE:
            case KeyEvent.KEYCODE_HEADSETHOOK: return "MediaPlayPause";
            case KeyEvent.KEYCODE_MEDIA_PLAY: return "MediaPlay";
            case KeyEvent.KEYCODE_MEDIA_PAUSE: return "MediaPause";
            case KeyEvent.KEYCODE_MEDIA_STOP: return "MediaStop";
            case KeyEvent.KEYCODE_MEDIA_NEXT: return "MediaTrackNext";
            case KeyEvent.KEYCODE_MEDIA_PREVIOUS: return "MediaTrackPrevious";
            case KeyEvent.KEYCODE_MEDIA_FAST_FORWARD: return "MediaFastForward";
            case KeyEvent.KEYCODE_MEDIA_REWIND: return "MediaRewind";
            case KeyEvent.KEYCODE_MENU: return "ContextMenu";
            default: return null;
        }
    }

    @Override public boolean dispatchKeyEvent(KeyEvent e) {
        if (web == null) return super.dispatchKeyEvent(e);
        String media = mediaKey(e.getKeyCode());
        if (media != null) {
            if (e.getAction() == KeyEvent.ACTION_DOWN) {
                web.evaluateJavascript("dispatchEvent(new KeyboardEvent('keydown',{key:'" + media + "',repeat:"
                        + (e.getRepeatCount() > 0) + ",bubbles:true,cancelable:true}))", null);
            }
            return true;
        }
        if (e.getKeyCode() == KeyEvent.KEYCODE_BACK) {
            if (finishing) return true;
            // Held Back goes straight to the list of Macs.
            if (e.getAction() == KeyEvent.ACTION_DOWN && e.getRepeatCount() == 3) { back(null); return true; }
            if (e.getAction() == KeyEvent.ACTION_UP && !e.isCanceled() && e.getRepeatCount() == 0) {
                // Back closes the page's panel first (it keeps a history step while open), then leaves.
                if (web.canGoBack()) web.goBack(); else back(null);
            }
            return true;
        }
        return super.dispatchKeyEvent(e);
    }
}
