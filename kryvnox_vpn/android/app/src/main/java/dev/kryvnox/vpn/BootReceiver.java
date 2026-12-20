package dev.kryvnox.vpn;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.os.Build;
import android.util.Log;

/**
 * Restores the VPN tunnel after device boot when the user has enabled
 * "Auto-connect on boot".
 *
 * The receiver reads the last tunnel config from the app's own encrypted
 * storage (sealed JSON in kryvnox_data/), decrypts it with the same
 * CryptoService the Dart side uses, and hands it straight to
 * KryvnoxVpnService — no Flutter engine is launched, so boot is fast and
 * works even if the user never opens the app again.
 *
 * Android 12+ requires the app to have been launched at least once since
 * install for BOOT_COMPLETED to be delivered; the system handles that.
 */
public class BootReceiver extends BroadcastReceiver {
    private static final String TAG = "KryvnoxBootReceiver";

    @Override
    public void onReceive(Context context, Intent intent) {
        if (intent == null) return;
        final String action = intent.getAction();
        if (!Intent.ACTION_BOOT_COMPLETED.equals(action)
                && !"android.intent.action.QUICKBOOT_POWERON".equals(action)) {
            return;
        }

        try {
            final BootAutoConnect autoConnect = BootAutoConnect.load(context);
            if (autoConnect == null || !autoConnect.enabled
                    || autoConnect.config == null
                    || autoConnect.config.trim().isEmpty()) {
                Log.d(TAG, "Auto-connect disabled or no saved tunnel; skipping");
                return;
            }

            final Intent vpn = new Intent(context, KryvnoxVpnService.class);
            vpn.setAction(KryvnoxVpnService.ACTION_START);
            vpn.putExtra(KryvnoxVpnService.EXTRA_CONFIG, autoConnect.config);
            vpn.putExtra(KryvnoxVpnService.EXTRA_ENGINE, autoConnect.engine);
            vpn.putExtra(KryvnoxVpnService.EXTRA_KILL_SWITCH, autoConnect.killSwitch);
            vpn.putExtra(KryvnoxVpnService.EXTRA_IPV6_BLOCK, autoConnect.ipv6Block);
            vpn.putExtra(KryvnoxVpnService.EXTRA_DOH, autoConnect.doh);
            KryvnoxVpnService.attachCallerToken(vpn);
            // No ResultReceiver: boot has nothing to report back to.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(vpn);
            } else {
                context.startService(vpn);
            }
            Log.i(TAG, "Auto-connect: tunnel restore requested ("
                    + autoConnect.engine + ")");
        } catch (Exception error) {
            // Never crash the boot broadcast — the user can always connect
            // manually from the app.
            Log.e(TAG, "Auto-connect failed", error);
        }
    }
}
