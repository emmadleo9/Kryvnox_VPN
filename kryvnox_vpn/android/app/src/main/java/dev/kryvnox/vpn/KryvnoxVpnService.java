package dev.kryvnox.vpn;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.content.Intent;
import android.os.IBinder;
import android.util.Log;
import android.os.Build;
import android.net.VpnService;

import com.wireguard.android.backend.Backend;
import com.wireguard.android.backend.GoBackend;
import com.wireguard.android.backend.Statistics;
import com.wireguard.android.backend.Tunnel;
import com.wireguard.config.Config;

import java.io.BufferedReader;
import java.io.StringReader;
import java.util.HashMap;
import java.util.Map;

public class KryvnoxVpnService extends VpnService implements Tunnel {
    private static final String TAG = "KryvnoxVpnService";
    public static final String ACTION_START = "dev.kryvnox.vpn.START";
    public static final String ACTION_STOP = "dev.kryvnox.vpn.STOP";
    public static final String EXTRA_CONFIG = "config";
    public static final String EXTRA_KILL_SWITCH = "killSwitch";
    public static final String EXTRA_IPV6_BLOCK = "ipv6Block";
    public static final String EXTRA_DOH = "doh";
    private static final int NOTIFICATION_ID = 1;

    private Backend backend;
    private Tunnel.State state = Tunnel.State.DOWN;
    private static KryvnoxVpnService instance;

    @Override
    public void onCreate() {
        super.onCreate();
        Log.d(TAG, "KryvnoxVpnService onCreate");
        instance = this;
        backend = new GoBackend(this);
        createNotificationChannel();
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        Log.d(TAG, "KryvnoxVpnService onStartCommand");
        if (intent == null) {
            return START_NOT_STICKY;
        }

        if (ACTION_STOP.equals(intent.getAction())) {
            stopTunnel();
            stopForeground(true);
            stopSelf();
            return START_NOT_STICKY;
        }

        if (ACTION_START.equals(intent.getAction())) {
            String configText = intent.getStringExtra(EXTRA_CONFIG);
            if (configText == null || configText.trim().isEmpty()) {
                stopTunnel();
                stopSelf();
                return START_NOT_STICKY;
            }
            startForeground(NOTIFICATION_ID, buildNotification());
            startTunnel(
                    configText,
                    intent.getBooleanExtra(EXTRA_KILL_SWITCH, true),
                    intent.getBooleanExtra(EXTRA_IPV6_BLOCK, true),
                    intent.getBooleanExtra(EXTRA_DOH, true));
        }
        return START_STICKY;
    }

    @Override
    public IBinder onBind(Intent intent) {
        Log.d(TAG, "KryvnoxVpnService onBind");
        return null;
    }

    @Override
    public void onDestroy() {
        stopTunnel();
        if (instance == this) {
            instance = null;
        }
        super.onDestroy();
        Log.d(TAG, "KryvnoxVpnService onDestroy");
    }

    public static Map<String, Long> readTrafficStats() throws Exception {
        KryvnoxVpnService service = instance;
        if (service == null || service.backend == null
                || service.state != Tunnel.State.UP) {
            throw new IllegalStateException("VPN tunnel is not connected");
        }
        Statistics stats = service.backend.getStatistics(service);
        Map<String, Long> result = new HashMap<>();
        result.put("rxBytes", stats.totalRx());
        result.put("txBytes", stats.totalTx());
        return result;
    }

    private void startTunnel(
            String configText, boolean killSwitch, boolean ipv6Block, boolean doh) {
        try {
            Config config = Config.parse(
                    new BufferedReader(new StringReader(configText)));
            Log.d(TAG, "Tunnel settings: killSwitch=" + killSwitch
                    + ", ipv6Block=" + ipv6Block + ", doh=" + doh);
            backend.setState(this, Tunnel.State.UP, config);
        } catch (Exception error) {
            Log.e(TAG, "Unable to start WireGuard tunnel", error);
            state = Tunnel.State.DOWN;
            stopForeground(true);
            stopSelf();
        }
    }

    private void stopTunnel() {
        try {
            if (backend != null) {
                backend.setState(this, Tunnel.State.DOWN, null);
            }
        } catch (Exception error) {
            Log.e(TAG, "Unable to stop WireGuard tunnel", error);
        }
        state = Tunnel.State.DOWN;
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

    private Notification buildNotification() {
        Notification.Builder builder;
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            builder = new Notification.Builder(this, "kryvnox_vpn");
        } else {
            builder = new Notification.Builder(this);
        }
        return builder
                .setSmallIcon(android.R.mipmap.sym_def_app_icon)
                .setContentTitle("Kryvnox VPN")
                .setContentText("VPN tunnel is active")
                .setOngoing(true)
                .build();
    }
}
