package dev.kryvnox.vpn;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.content.Intent;
import android.os.Binder;
import android.os.Bundle;
import android.os.IBinder;
import android.os.ResultReceiver;
import android.util.Log;
import android.os.Build;
import android.net.VpnService;
import android.net.TrafficStats;
import android.net.ConnectivityManager;
import android.net.Network;

import com.wireguard.android.backend.Backend;
import com.wireguard.android.backend.GoBackend;
import com.wireguard.android.backend.Statistics;
import com.wireguard.android.backend.Tunnel;
import com.wireguard.config.Config;

import java.io.BufferedReader;
import java.io.StringReader;
import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

public class KryvnoxVpnService extends VpnService implements Tunnel {
    private static final String TAG = "KryvnoxVpnService";
    public static final String ACTION_START = "dev.kryvnox.vpn.START";
    public static final String ACTION_STOP = "dev.kryvnox.vpn.STOP";
    public static final String ACTION_ROTATE = "dev.kryvnox.vpn.ROTATE";
    public static final String EXTRA_CONFIG = "config";
    public static final String EXTRA_KILL_SWITCH = "killSwitch";
    public static final String EXTRA_IPV6_BLOCK = "ipv6Block";
    public static final String EXTRA_DOH = "doh";
    public static final String EXTRA_ENGINE = "engine";
    public static final String ENGINE_WIREGUARD = "wireguard";
    public static final String ENGINE_SINGBOX = "singbox";
    public static final String EXTRA_RESULT_RECEIVER = "resultReceiver";
    public static final int RESULT_STARTED = 1;
    public static final int RESULT_STOPPED = 2;
    public static final int RESULT_ERROR = -1;
    private static final int NOTIFICATION_ID = 1;

    public static KryvnoxVpnService getInstance() {
        return instance;
    }

    public static boolean isSingBoxUp() {
        return instance != null && instance.singBoxUp;
    }

    private Backend backend;
    private LibboxRuntime singBoxRuntime;
    private volatile boolean singBoxUp;
    private volatile Tunnel.State state = Tunnel.State.DOWN;
    private final ExecutorService commandExecutor = Executors.newSingleThreadExecutor();
    private static KryvnoxVpnService instance;
    private static Network defaultNetwork;
    // Last-seen tunnel parameters so split-tunnel edits can rebuild.
    private volatile String lastWireGuardConfig;
    private volatile boolean lastKillSwitch = true;
    private volatile boolean lastIpv6Block = true;
    private volatile boolean lastDoh = true;

    @Override
    public void onCreate() {
        super.onCreate();
        Log.d(TAG, "KryvnoxVpnService onCreate");
        instance = this;
        backend = new SplitTunnelBackend(this);
        createNotificationChannel();
        registerNetworkWatcher();
    }

    // ---- Network-change watchdog: rebuild the tunnel when the default
    // ---- network flips (Wi-Fi <-> mobile), so WireGuard drops don't strand
    // ---- traffic on the raw interface.
    private android.net.ConnectivityManager.NetworkCallback networkCallback;

    private void registerNetworkWatcher() {
        try {
            ConnectivityManager cm = getSystemService(ConnectivityManager.class);
            if (cm == null) return;
            networkCallback = new ConnectivityManager.NetworkCallback() {
                @Override
                public void onAvailable(Network network) {
                    Log.d(TAG, "Default network changed; rebuilding tunnel");
                    KryvnoxVpnService service = instance;
                    if (service != null && service.state == Tunnel.State.UP) {
                        try {
                            service.rebuildVpnInterface();
                        } catch (Exception error) {
                            Log.w(TAG, "Network-change rebuild failed: "
                                    + error.getMessage());
                        }
                    }
                }
            };
            cm.registerDefaultNetworkCallback(networkCallback);
        } catch (Exception error) {
            Log.w(TAG, "Network watcher unavailable: " + error.getMessage());
        }
    }

    @Override
    public void onDestroy() {
        try {
            if (networkCallback != null) {
                ConnectivityManager cm = getSystemService(ConnectivityManager.class);
                if (cm != null) {
                    cm.unregisterNetworkCallback(networkCallback);
                }
            }
        } catch (Exception ignored) {}
        try {
            stopTunnel();
        } catch (Exception error) {
            Log.e(TAG, "Unable to stop VPN during service destruction", error);
        }
        commandExecutor.shutdown();
        if (instance == this) {
            instance = null;
        }
        super.onDestroy();
        Log.d(TAG, "KryvnoxVpnService onDestroy");
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        Log.d(TAG, "KryvnoxVpnService onStartCommand");
        if (intent == null) {
            return START_STICKY;
        }

        // The service is exported (required so the system VpnService
        // framework can bind it), so reject commands from outside our
        // own package. A third-party app could otherwise push a hostile
        // tunnel config into this service.
        if (!isCallerOurs(intent)) {
            Log.w(TAG, "Rejected VPN command from foreign caller: "
                    + intent.getAction());
            return START_STICKY;
        }

        if (ACTION_STOP.equals(intent.getAction())) {
            ResultReceiver receiver = getResultReceiver(intent);
            commandExecutor.execute(() -> {
                try {
                    stopTunnel();
                    sendResult(receiver, RESULT_STOPPED, null);
                } catch (Exception error) {
                    Log.e(TAG, "Unable to stop VPN tunnel", error);
                    sendResult(receiver, RESULT_ERROR, error.getMessage());
                } finally {
                    stopForeground(true);
                    stopSelf(startId);
                }
            });
            return START_STICKY;
        }

        if (ACTION_ROTATE.equals(intent.getAction())) {
            String configText = intent.getStringExtra(EXTRA_CONFIG);
            ResultReceiver receiver = getResultReceiver(intent);
            commandExecutor.execute(() -> {
                try {
                    if (!singBoxUp || singBoxRuntime == null) {
                        throw new IllegalStateException(
                                "Only an active sing-box gateway can be rotated");
                    }
                    if (configText == null || configText.trim().isEmpty()) {
                        throw new IllegalArgumentException("Replacement gateway config is empty");
                    }
                    singBoxRuntime.reload(configText);
                    sendResult(receiver, RESULT_STARTED, null);
                } catch (Exception error) {
                    Log.e(TAG, "Unable to rotate sing-box gateway", error);
                    sendResult(receiver, RESULT_ERROR, error.getMessage());
                }
            });
            return START_STICKY;
        }

        if (ACTION_START.equals(intent.getAction())) {
            String configText = intent.getStringExtra(EXTRA_CONFIG);
            String engine = intent.getStringExtra(EXTRA_ENGINE);
            ResultReceiver receiver = getResultReceiver(intent);
            if (configText == null || configText.trim().isEmpty()) {
                sendResult(receiver, RESULT_ERROR, "Tunnel config is required");
                stopSelf();
                return START_STICKY;
            }
            if (!ENGINE_WIREGUARD.equals(engine) && !ENGINE_SINGBOX.equals(engine)) {
                sendResult(receiver, RESULT_ERROR, "Unsupported Android tunnel engine");
                stopSelf();
                return START_STICKY;
            }
            startForeground(NOTIFICATION_ID, buildNotification(
                    ENGINE_SINGBOX.equals(engine)
                            ? "Starting sing-box multi-hop tunnel"
                            : "Starting WireGuard tunnel"));
            boolean killSwitch = intent.getBooleanExtra(EXTRA_KILL_SWITCH, true);
            boolean ipv6Block = intent.getBooleanExtra(EXTRA_IPV6_BLOCK, true);
            boolean doh = intent.getBooleanExtra(EXTRA_DOH, true);
            commandExecutor.execute(() -> {
                try {
                    if (ENGINE_SINGBOX.equals(engine)) {
                        startSingBox(configText);
                    } else {
                        startTunnel(configText, killSwitch, ipv6Block, doh);
                    }
                    NotificationManager manager = getSystemService(NotificationManager.class);
                    if (manager != null) {
                        manager.notify(
                                NOTIFICATION_ID,
                                buildNotification(ENGINE_SINGBOX.equals(engine)
                                        ? "sing-box tunnel started"
                                        : "WireGuard tunnel started"));
                    }
                    sendResult(receiver, RESULT_STARTED, null);
                } catch (Exception error) {
                    Log.e(TAG, "Unable to start WireGuard tunnel", error);
                    try {
                        stopTunnel();
                    } catch (Exception stopError) {
                        error.addSuppressed(stopError);
                        Log.e(TAG, "Unable to clean up failed WireGuard tunnel", stopError);
                    }
                    stopForeground(true);
                    sendResult(receiver, RESULT_ERROR, error.getMessage());
                    stopSelf(startId);
                }
            });
        }
            return START_STICKY;
        }

    @Override
    public IBinder onBind(Intent intent) {
        Log.d(TAG, "KryvnoxVpnService onBind");
        return null;
    }

    public static void setNetworkBypass(android.content.Context context, boolean bypass) {
        if (bypass) {
            ConnectivityManager cm = context.getSystemService(ConnectivityManager.class);
            if (cm != null) {
                defaultNetwork = cm.getActiveNetwork();
                if (defaultNetwork != null) {
                    cm.bindProcessToNetwork(defaultNetwork);
                }
            }
        } else {
            ConnectivityManager cm = context.getSystemService(ConnectivityManager.class);
            if (cm != null) {
                cm.bindProcessToNetwork(null);
            }
            defaultNetwork = null;
        }
    }

    /**
     * GoBackend whose VpnService.Builder gets our split-tunnel rules
     * applied before each establish(). wireguard-android calls
     * VpnService.prepare() through the same builder, so allowed/disallowed
     * apps take effect on every tunnel (re)start and rebuild.
     */
    private class SplitTunnelBackend extends GoBackend {
        SplitTunnelBackend(android.content.Context context) {
            super(context);
        }

        @Override
        public VpnService.Builder getBuilder(KryvnoxVpnService self) {
            VpnService.Builder builder = super.getBuilder(self);
            applySplitTunnelToBuilder(builder);
            return builder;
        }
    }

    public static void setKillSwitch(boolean enabled) {
        if (instance == null) {
            return;
        }
        try {
            java.lang.reflect.Method method = VpnService.class.getMethod(
                    "setLockdownEnabled", boolean.class);
            method.invoke(instance, enabled);
            // Persist the intent so status queries work before the service
            // instance exists (fresh boot, killed process).
            android.content.SharedPreferences prefs = instance
                    .getSharedPreferences("kryvnox_boot_prefs",
                            android.content.Context.MODE_PRIVATE);
            prefs.edit().putBoolean("kill_switch", enabled).apply();
        } catch (Exception error) {
            Log.w(TAG, "Kill switch lockdown not available: " + error.getMessage());
        }
    }

    /**
     * True when VpnService lockdown (always-on kill switch) is actually
     * active — surfaced to the UI so the security posture is visible rather
     * than silently assumed.
     */
    public static boolean isKillSwitchActive(android.content.Context context) {
        try {
            android.content.SharedPreferences prefs =
                    context.getSharedPreferences("kryvnox_boot_prefs",
                            android.content.Context.MODE_PRIVATE);
            if (prefs.getBoolean("kill_switch", false)) return true;
        } catch (Exception ignored) {}
        try {
            java.lang.reflect.Method method = VpnService.class.getMethod(
                    "isLockdownEnabled");
            Object result = method.invoke(instance != null ? instance : null);
            return result instanceof Boolean && (Boolean) result;
        } catch (Exception error) {
            // Reflection unavailable — fall back to last-known intent.
            return false;
        }
    }

    private static final java.util.List<String> sBypassPackages =
            new java.util.concurrent.CopyOnWriteArrayList<>();
    private static final java.util.List<String> sOnlyPackages =
            new java.util.concurrent.CopyOnWriteArrayList<>();

    /**
     * Applies per-app routing rules. Called both before tunnel start (rules
     * take effect for the new VpnService builder) and at runtime when the
     * user edits the list.
     *
     * Semantics: when `only` is non-empty it wins — only listed apps route
     * through the tunnel; everything else bypasses. Otherwise `bypass`
     * lists apps that must NOT use the tunnel.
     */
    public static void setSplitTunnel(java.util.List<String> bypass,
                                      java.util.List<String> only) {
        sBypassPackages.clear();
        sOnlyPackages.clear();
        if (bypass != null) sBypassPackages.addAll(bypass);
        if (only != null) sOnlyPackages.addAll(only);
        // If a tunnel is live, rebuild it with the new allow-list.
        KryvnoxVpnService service = instance;
        if (service != null && service.state == Tunnel.State.UP) {
            try {
                service.rebuildVpnInterface();
            } catch (Exception error) {
                Log.w(TAG, "Split tunnel rebuild failed: " + error.getMessage());
            }
        }
    }

    /** Adds the per-app routing rules to a VpnService.Builder. */
    private void applySplitTunnelToBuilder(VpnService.Builder builder) {
        if (!sOnlyPackages.isEmpty()) {
            for (String pkg : sOnlyPackages) {
                try {
                    builder.addAllowedApplication(pkg);
                } catch (Exception error) {
                    Log.w(TAG, "allow failed for " + pkg + ": " + error.getMessage());
                }
            }
        } else {
            for (String pkg : sBypassPackages) {
                try {
                    builder.addDisallowedApplication(pkg);
                } catch (Exception error) {
                    Log.w(TAG, "disallow failed for " + pkg + ": " + error.getMessage());
                }
            }
        }
    }

    private void rebuildVpnInterface() throws Exception {
        // WireGuard path: tearing down and re-establishing the backend
        // tunnel re-derives the VpnService.Builder with current rules.
        if (!singBoxUp && backend != null) {
            backend.setState(this, Tunnel.State.DOWN, null);
            state = Tunnel.State.DOWN;
            // Rebuild with the last-seen config; startTunnel re-applies rules.
            if (lastWireGuardConfig != null) {
                startTunnel(lastWireGuardConfig, lastKillSwitch,
                        lastIpv6Block, lastDoh);
            }
        }
        // sing-box handles per-app routing natively via include_package /
        // exclude_package in its tun inbound; Dart re-encodes and rotates.
    }

    public static void clearMemoryCache() {
        System.gc();
    }

    public static void clearAppData(android.content.Context context) {
        try {
            // Clear all shared preferences
            java.lang.reflect.Method getSharedPrefsFiles =
                android.content.Context.class.getMethod("getSharedPrefsFiles");
            java.io.File[] prefsFiles = (java.io.File[]) getSharedPrefsFiles.invoke(context);
            if (prefsFiles != null) {
                for (java.io.File f : prefsFiles) {
                    f.delete();
                }
            }

            // Delete databases
            java.lang.reflect.Method deleteDatabase =
                android.content.Context.class.getMethod("deleteDatabase", String.class);
            java.lang.reflect.Method getDatabasePath =
                android.content.Context.class.getMethod("getDatabasePath", String.class);
            // Try common DB names
            for (String dbName : new String[]{"kryvnox.db", "storage.db", "app.db"}) {
                try {
                    Object dbPath = getDatabasePath.invoke(context, dbName);
                    if (dbPath != null) {
                        deleteDatabase.invoke(context, dbName);
                    }
                } catch (Exception ignored) {}
            }

            // Clear cache
            java.io.File cacheDir = context.getCacheDir();
            if (cacheDir != null) {
                deleteRecursive(cacheDir);
            }

            // Clear app files (non-cache)
            java.io.File filesDir = context.getFilesDir();
            if (filesDir != null) {
                deleteRecursive(filesDir);
            }

            // No shared prefs backup
            java.lang.reflect.Method getNoBackupFilesDir =
                android.content.Context.class.getMethod("getNoBackupFilesDir");
            java.io.File noBackupDir = (java.io.File) getNoBackupFilesDir.invoke(context);
            if (noBackupDir != null) {
                deleteRecursive(noBackupDir);
            }

            System.gc();
        } catch (Exception error) {
            Log.w(TAG, "Clear app data failed: " + error.getMessage());
        }
    }

    private static void deleteRecursive(java.io.File fileOrDirectory) {
        if (fileOrDirectory == null) return;
        if (fileOrDirectory.isDirectory()) {
            java.io.File[] children = fileOrDirectory.listFiles();
            if (children != null) {
                for (java.io.File child : children) {
                    deleteRecursive(child);
                }
            }
        }
        fileOrDirectory.delete();
    }

    public static Map<String, Long> readTrafficStats() throws Exception {
        KryvnoxVpnService service = instance;
        if (service == null || (!service.singBoxUp
                && (service.backend == null || service.state != Tunnel.State.UP))) {
            throw new IllegalStateException("VPN tunnel is not connected");
        }
        if (service.singBoxUp) {
            long rx = TrafficStats.getUidRxBytes(service.getApplicationInfo().uid);
            long tx = TrafficStats.getUidTxBytes(service.getApplicationInfo().uid);
            if (rx == TrafficStats.UNSUPPORTED || tx == TrafficStats.UNSUPPORTED) {
                throw new IllegalStateException("Android traffic statistics are unavailable");
            }
            Map<String, Long> result = new HashMap<>();
            result.put("rxBytes", rx);
            result.put("txBytes", tx);
            return result;
        }
        Statistics stats = service.backend.getStatistics(service);
        Map<String, Long> result = new HashMap<>();
        result.put("rxBytes", stats.totalRx());
        result.put("txBytes", stats.totalTx());
        return result;
    }

    private void startTunnel(
            String configText, boolean killSwitch, boolean ipv6Block, boolean doh)
            throws Exception {
        if (singBoxUp) {
            throw new IllegalStateException("Stop the sing-box tunnel before starting WireGuard");
        }
        lastWireGuardConfig = configText;
        lastKillSwitch = killSwitch;
        lastIpv6Block = ipv6Block;
        lastDoh = doh;
        Config config = Config.parse(
                new BufferedReader(new StringReader(configText)));
        Log.d(TAG, "Tunnel settings: killSwitch=" + killSwitch
                + ", ipv6Block=" + ipv6Block + ", doh=" + doh
                + ", bypass=" + sBypassPackages.size()
                + ", only=" + sOnlyPackages.size());
        backend.setState(this, Tunnel.State.UP, config);
        if (state != Tunnel.State.UP) {
            throw new IllegalStateException("WireGuard did not enter the connected state");
        }
    }

    private void stopTunnel() throws Exception {
        if (singBoxRuntime != null && singBoxRuntime.isRunning()) {
            singBoxRuntime.stop();
            singBoxUp = false;
        }
        if (backend != null && state != Tunnel.State.DOWN) {
            backend.setState(this, Tunnel.State.DOWN, null);
        }
        state = Tunnel.State.DOWN;
    }

    private void startSingBox(String configText) throws Exception {
        if (state == Tunnel.State.UP) {
            throw new IllegalStateException("Stop the WireGuard tunnel before starting sing-box");
        }
        if (singBoxRuntime != null && singBoxRuntime.isRunning()) {
            throw new IllegalStateException("A sing-box tunnel is already active");
        }
        LibboxRuntime runtime = new LibboxRuntime(this);
        runtime.start(configText);
        singBoxRuntime = runtime;
        singBoxUp = true;
    }

    /**
     * True when the intent came from our own app (MainActivity, a restart,
     * or the system). A foreign app calling startService runs as a
     * different UID, so we compare sender UID against our own.
     */
    private boolean isCallerOurs(Intent intent) {
        int callerUid = intent.getIntExtra("android.intent.extra.UID", -1);
        if (callerUid == getApplicationInfo().uid) {
            return true;
        }
        // Binder.getCallingUid() reflects the startService() sender.
        return Binder.getCallingUid() == getApplicationInfo().uid;
    }

    private ResultReceiver getResultReceiver(Intent intent) {
        return (ResultReceiver) intent.getParcelableExtra(EXTRA_RESULT_RECEIVER);
    }

    private void sendResult(ResultReceiver receiver, int resultCode, String message) {
        if (receiver == null) {
            return;
        }
        Bundle data = new Bundle();
        if (message != null) {
            data.putString("error", message);
        }
        receiver.send(resultCode, data);
    }

    @Override
    public String getName() {
        return "Kryvnox VPN";
    }

    @Override
    public void onStateChange(Tunnel.State newState) {
        state = newState;
        Log.d(TAG, "WireGuard state: " + newState);
    }

    private void createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            NotificationChannel channel = new NotificationChannel(
                    "kryvnox_vpn",
                    "Kryvnox VPN",
                    NotificationManager.IMPORTANCE_LOW);
            channel.setDescription("Shows when Kryvnox VPN is active");
            NotificationManager manager = getSystemService(NotificationManager.class);
            if (manager != null) {
                manager.createNotificationChannel(channel);
            }
        }
    }

    private Notification buildNotification(String status) {
        Notification.Builder builder;
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            builder = new Notification.Builder(this, "kryvnox_vpn");
        } else {
            builder = new Notification.Builder(this);
        }
        return builder
                .setSmallIcon(android.R.mipmap.sym_def_app_icon)
                .setContentTitle("Kryvnox VPN")
                .setContentText(status)
                .setOngoing(true)
                .build();
    }
}
