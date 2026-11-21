package dev.kryvnox.vpn;

import android.content.Intent;
import android.net.VpnService;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.IBinder;
import android.os.ParcelFileDescriptor;
import android.util.Log;

import java.io.FileDescriptor;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.nio.ByteBuffer;

/**
 * KryvnoxVpnService - Android VpnService implementation.
 * Provides TUN interface for kill switch and traffic routing.
 * Kill switch: all traffic must go through TUN; non-TUN traffic is dropped.
 */
public class KryvnoxVpnService extends VpnService {
    private static final String TAG = "KryvnoxVpnService";
    private static final int MTU = 1420;

    private ParcelFileDescriptor vpnInterface;
    private FileInputStream vpnInput;
    private FileOutputStream vpnOutput;
    private HandlerThread workerThread;
    private Handler workerHandler;
    private boolean running = false;

    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        if (intent != null && intent.getBooleanExtra("STOP_VPN", false)) {
            stopVPN();
            return START_NOT_STICKY;
        }
        startVPN();
        return START_STICKY;
    }

    private void startVPN() {
        Builder builder = new Builder();
        builder.setMtu(MTU);
        builder.addAddress("172.19.0.1", 30);
        builder.addRoute("0.0.0.0", 0); // Route all traffic through TUN (kill switch)
        builder.addDnsServer("1.1.1.1"); // DoH upstream

        vpnInterface = builder.establish();
        if (vpnInterface == null) {
            Log.e(TAG, "Failed to establish VPN interface");
            return;
        }

        try {
            FileDescriptor fd = vpnInterface.getFileDescriptor();
            vpnInput = new FileInputStream(fd);
            vpnOutput = new FileOutputStream(fd);

            workerThread = new HandlerThread("KryvnoxVPN-Worker");
            workerThread.start();
            workerHandler = new Handler(workerThread.getLooper());
            running = true;

            workerHandler.post(this::readLoop);
            Log.i(TAG, "Kryvnox VPN service started (kill switch active)");
        } catch (Exception e) {
            Log.e(TAG, "Failed to initialize VPN streams", e);
            stopVPN();
        }
    }

    private void readLoop() {
        ByteBuffer buffer = ByteBuffer.allocate(65536);
        while (running && vpnInput != null) {
            try {
                int len = vpnInput.read(buffer.array());
                if (len > 0) {
                    // In Day 1, packets are forwarded to the local Go daemon via FFI/socket.
                    // The daemon handles encryption and sends back encrypted packets.
                    // Here we simply acknowledge receipt (placeholder for sing-box integration).
                    buffer.clear();
                }
            } catch (Exception e) {
                if (running) {
                    Log.e(TAG, "VPN read error", e);
                }
                break;
            }
        }
    }

    private void stopVPN() {
        running = false;
        try {
            if (vpnInput != null) vpnInput.close();
        } catch (Exception ignored) {}
        try {
            if (vpnOutput != null) vpnOutput.close();
        } catch (Exception ignored) {}
        try {
            if (vpnInterface != null) vpnInterface.close();
        } catch (Exception ignored) {}
        if (workerThread != null) {
            workerThread.quitSafely();
        }
        vpnInput = null;
        vpnOutput = null;
        vpnInterface = null;
        workerThread = null;
        workerHandler = null;
        Log.i(TAG, "Kryvnox VPN service stopped");
    }

    @Override
    public void onDestroy() {
        stopVPN();
        super.onDestroy();
    }
}
