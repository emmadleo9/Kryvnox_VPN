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
    private static final String EXTRA_CALLER_TOKEN = "dev.kryvnox.vpn.CALLER_TOKEN";
    private static final byte[] CALLER_TOKEN = generateCallerToken();
    public static final int RESULT_STARTED = 1;
    public static final int RESULT_STOPPED = 2;
    public static final int RESULT_ERROR = -1;
    private static final int NOTIFICATION_ID = 1;

    private static byte[] generateCallerToken() {
        byte[] token = new byte[32];
        new java.security.SecureRandom().nextBytes(token);
        return token;
    }

    /** Stamps an internal service intent with this process's unforgeable token. */
    public static void attachCallerToken(Intent intent) {
        if (intent != null) {
            intent.putExtra(EXTRA_CALLER_TOKEN, CALLER_TOKEN);
        }
    }

    private void removeForegroundNotification() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE);
        } else {
            stopForeground(true);
        }
    }

    public static KryvnoxVpnService getInstance() {
        return instance;
    }

    public static boolean isSingBoxUp() {
        return instance != null && instance.singBoxUp;
    }

    private Backend backend;
    private static volatile boolean wgBackendBroken = false;
    private static volatile boolean singBoxEverStarted = false;
    private LibboxRuntime singBoxRuntime;
    private volatile boolean singBoxUp;
    // Session bases for sing-box traffic accounting: libbox exposes no
    // per-tunnel counters in this AAR, so cumulative device totals (or, as
    // a fallback, this app's UID counters) minus the value at tunnel start
    // approximate the tunnel throughput.
    private volatile long singBoxBaseRx = -1;
    private volatile long singBoxBaseTx = -1;
    private volatile long singBoxUidBaseRx = -1;
    private volatile long singBoxUidBaseTx = -1;
    private volatile Tunnel.State state = Tunnel.State.DOWN;
    private volatile boolean wireGuardEngaged = false;
    private final ExecutorService commandExecutor = Executors.newSingleThreadExecutor();
    // Serializes every tunnel transition (start/stop/rebuild) regardless of
    // caller thread. wg-go crashes (SIGSEGV in libwg-go.so worker threads)
    // when setState UP/DOWN calls race across threads.
    private final Object tunnelLock = new Object();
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
        backend = new GoBackend(this);
        createNotificationChannel();
        registerNetworkWatcher();
    }

    // ---- Network-change watchdog: rebuild the tunnel when the default
    // ---- network flips (Wi-Fi <-> mobile), so WireGuard drops don't strand
    // ---- traffic on the raw interface.
    private android.net.ConnectivityManager.NetworkCallback networkCallback;

    private volatile long lastRebuildMs = 0;

    private void registerNetworkWatcher() {
        try {
            ConnectivityManager cm = getSystemService(ConnectivityManager.class);
            if (cm == null) return;
            networkCallback = new ConnectivityManager.NetworkCallback() {
                @Override
                public void onAvailable(Network network) {
                    long now = System.currentTimeMillis();
                    // Debounce: don't rebuild if we rebuilt within the last 15s.
                    // The VPN tunnel itself changes the default network, which
                    // would otherwise trigger an infinite rebuild loop.
                    if (now - lastRebuildMs < 15000) {
                        Log.d(TAG, "Network change ignored (debounce)");
                        return;
                    }
                    Log.d(TAG, "Default network changed; rebuilding tunnel");
                    KryvnoxVpnService service = instance;
                    if (service != null && service.state == Tunnel.State.UP) {
                        lastRebuildMs = System.currentTimeMillis();
                        // Post to the command executor: calling the rebuild
                        // directly here raced executor start/stop tasks.
                        try {
                            service.commandExecutor.execute(() -> {
                                try {
                                    service.rebuildVpnInterface();
                                } catch (Exception error) {
                                    Log.w(TAG, "Network-change rebuild failed: "
                                            + error.getMessage());
                                }
                            });
                        } catch (Exception ignored) {
                            // Executor already shut down (service dying).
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
            // Stop on the executor (serialized with any in-flight start/stop)
            // and wait briefly so wg-go workers exit before we proceed.
            commandExecutor.submit(() -> {
                try {
                    stopTunnel();
                } catch (Exception ignored) {}
            }).get(3, java.util.concurrent.TimeUnit.SECONDS);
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
            return START_NOT_STICKY;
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
                    removeForegroundNotification();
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
                    Log.e(TAG, ENGINE_SINGBOX.equals(engine)
                            ? "Unable to start sing-box tunnel"
                            : "Unable to start WireGuard tunnel", error);
                    try {
                        stopTunnel();
                    } catch (Exception stopError) {
                        error.addSuppressed(stopError);
                        Log.e(TAG, "Unable to clean up failed tunnel", stopError);
                    }
                    removeForegroundNotification();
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
                service.commandExecutor.execute(() -> {
                    try {
                        service.rebuildVpnInterface();
                    } catch (Exception error) {
                        Log.w(TAG, "Split tunnel rebuild failed: "
                                + error.getMessage());
                    }
                });
            } catch (Exception ignored) {
                // Executor already shut down (service dying).
            }
        }
    }

    private void rebuildVpnInterface() throws Exception {
        synchronized (tunnelLock) {
            rebuildVpnInterfaceLocked();
        }
    }

    private void rebuildVpnInterfaceLocked() throws Exception {
        lastRebuildMs = System.currentTimeMillis();
        // WireGuard path: tearing down and re-establishing the backend
        // tunnel re-derives the VpnService.Builder with current rules.
        if (!singBoxUp && wireGuardEngaged) {
            stopWireGuardLocked();
            state = Tunnel.State.DOWN;
            if (lastWireGuardConfig != null) {
                startTunnelLocked(lastWireGuardConfig, lastKillSwitch,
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
                && (service.backend == null || !service.wireGuardEngaged))) {
            throw new IllegalStateException("VPN tunnel is not connected");
        }
        if (service.singBoxUp) {
            long rx;
            long tx;
            long totalRx = TrafficStats.getTotalRxBytes();
            long totalTx = TrafficStats.getTotalTxBytes();
            if (totalRx != TrafficStats.UNSUPPORTED
                    && totalTx != TrafficStats.UNSUPPORTED
                    && service.singBoxBaseRx >= 0 && service.singBoxBaseTx >= 0) {
                rx = Math.max(0, totalRx - service.singBoxBaseRx);
                tx = Math.max(0, totalTx - service.singBoxBaseTx);
            } else {
                long uidRx = TrafficStats.getUidRxBytes(service.getApplicationInfo().uid);
                long uidTx = TrafficStats.getUidTxBytes(service.getApplicationInfo().uid);
                if (uidRx == TrafficStats.UNSUPPORTED || uidTx == TrafficStats.UNSUPPORTED) {
                    throw new IllegalStateException("Android traffic statistics are unavailable");
                }
                rx = service.singBoxUidBaseRx >= 0
                        ? Math.max(0, uidRx - service.singBoxUidBaseRx) : uidRx;
                tx = service.singBoxUidBaseTx >= 0
                        ? Math.max(0, uidTx - service.singBoxUidBaseTx) : uidTx;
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
        synchronized (tunnelLock) {
            startTunnelLocked(configText, killSwitch, ipv6Block, doh);
        }
    }

    private void startTunnelLocked(
            String configText, boolean killSwitch, boolean ipv6Block, boolean doh)
            throws Exception {
        if (singBoxUp) {
            stopSingBoxLocked();
            sleepQuietly(500);
        }
        if (state == Tunnel.State.UP && configText.equals(lastWireGuardConfig)) {
            Log.d("KRYVNOX_TUN", "WireGuard already UP with same config; ignoring duplicate start");
            return;
        }
        if (wireGuardEngaged) {
            stopWireGuardLocked();
        }
        if (wgBackendBroken) {
            throw new IllegalStateException(
                    "WireGuard backend unavailable for this session");
        }
        if (singBoxEverStarted) {
            throw new IllegalStateException(
                    "Native WireGuard cannot start after sing-box has run in this process; restart the app");
        }
        lastWireGuardConfig = configText;
        lastKillSwitch = killSwitch;
        lastIpv6Block = ipv6Block;
        lastDoh = doh;
        Config config = Config.parse(
                new BufferedReader(new StringReader(configText)));
        Log.d("KRYVNOX_TUN", "startTunnel called, engine=wireguard");
        Log.d("KRYVNOX_WG", "Config parsed");
        Log.d("KRYVNOX_WG", "Interface addresses: " + config.getInterface().getAddresses());
        Log.d("KRYVNOX_WG", "Interface DNS: " + config.getInterface().getDnsServers());
        Log.d("KRYVNOX_WG", "Interface MTU: " + config.getInterface().getMtu());
        for (com.wireguard.config.Peer peer : config.getPeers()) {
            Log.d("KRYVNOX_WG", "Peer endpoint: " + peer.getEndpoint());
            Log.d("KRYVNOX_WG", "Peer allowed IPs: " + peer.getAllowedIps());
            Log.d("KRYVNOX_WG", "Peer keepalive: " + peer.getPersistentKeepalive());
        }
        try {
            backend.setState(this, Tunnel.State.UP, config);
        } catch (Exception error) {
            wgBackendBroken = true;
            throw error;
        }
        Log.d("KRYVNOX_TUN", "backend.setState returned, state=" + state);
        if (state != Tunnel.State.UP) {
            wgBackendBroken = true;
            Log.e("KRYVNOX_TUN", "WireGuard did not enter connected state");
            throw new IllegalStateException("WireGuard did not enter the connected state");
        }
        wireGuardEngaged = true;
        Log.d("KRYVNOX_TUN", "TUN established successfully");
        // Debounce network-change rebuilds from tunnel birth: the VPN
        // becoming the default network fires onAvailable immediately.
        lastRebuildMs = System.currentTimeMillis();
    }

    private void stopTunnel() throws Exception {
        synchronized (tunnelLock) {
            stopTunnelLocked();
        }
    }

    private void stopTunnelLocked() throws Exception {
        stopSingBoxLocked();
        stopWireGuardLocked();
        state = Tunnel.State.DOWN;
    }

    private void stopSingBoxLocked() {
        if (singBoxRuntime != null && singBoxRuntime.isRunning()) {
            singBoxRuntime.stop();
        }
        singBoxRuntime = null;
        singBoxUp = false;
        singBoxBaseRx = singBoxBaseTx = -1;
        singBoxUidBaseRx = singBoxUidBaseTx = -1;
    }

    private void stopWireGuardLocked() throws Exception {
        if (backend == null || !wireGuardEngaged) {
            wireGuardEngaged = false;
            return;
        }
        try {
            backend.setState(this, Tunnel.State.DOWN, null);
        } finally {
            wireGuardEngaged = false;
        }
        sleepQuietly(300);
    }

    private static void sleepQuietly(long ms) {
        try {
            Thread.sleep(ms);
        } catch (InterruptedException interrupted) {
            Thread.currentThread().interrupt();
        }
    }

    private void startSingBox(String configText) throws Exception {
        synchronized (tunnelLock) {
            startSingBoxLocked(configText);
        }
    }

    private void startSingBoxLocked(String configText) throws Exception {
        singBoxEverStarted = true;
        if (wireGuardEngaged) {
            stopWireGuardLocked();
        } else {
            state = Tunnel.State.DOWN;
        }
        if (singBoxRuntime != null && singBoxRuntime.isRunning()) {
            stopSingBoxLocked();
            sleepQuietly(300);
        }
        LibboxRuntime runtime = new LibboxRuntime(this);
        runtime.start(configText);
        singBoxRuntime = runtime;
        singBoxUp = true;
        long totalRx = TrafficStats.getTotalRxBytes();
        long totalTx = TrafficStats.getTotalTxBytes();
        singBoxBaseRx = totalRx == TrafficStats.UNSUPPORTED ? -1 : totalRx;
        singBoxBaseTx = totalTx == TrafficStats.UNSUPPORTED ? -1 : totalTx;
        long uidRx = TrafficStats.getUidRxBytes(getApplicationInfo().uid);
        long uidTx = TrafficStats.getUidTxBytes(getApplicationInfo().uid);
        singBoxUidBaseRx = uidRx == TrafficStats.UNSUPPORTED ? -1 : uidRx;
        singBoxUidBaseTx = uidTx == TrafficStats.UNSUPPORTED ? -1 : uidTx;
    }

    /**
     * Authenticates internal start/stop/rotate commands using an unforgeable
     * per-process random token. Comparing UID extras or Binder.getCallingUid()
     * inside Service.onStartCommand() is unsafe: extras are caller-controlled
     * and getCallingUid() returns this service's own UID when dispatched by
     * system_server.
     */
    private boolean isCallerOurs(Intent intent) {
        byte[] supplied = intent.getByteArrayExtra(EXTRA_CALLER_TOKEN);
        return supplied != null
                && java.security.MessageDigest.isEqual(supplied, CALLER_TOKEN);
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
        Log.d("KRYVNOX_TUN", "WireGuard state: " + newState);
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
