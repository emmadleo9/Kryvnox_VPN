package dev.kryvnox.vpn;

import android.app.Service;
import android.content.Intent;
import android.os.IBinder;
import android.util.Log;

public class KryvnoxVpnService extends Service {
    private static final String TAG = "KryvnoxVpnService";

    @Override
    public void onCreate() {
        super.onCreate();
        Log.d(TAG, "KryvnoxVpnService onCreate");
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        Log.d(TAG, "KryvnoxVpnService onStartCommand");
        return START_NOT_STICKY;
    }

    @Override
    public IBinder onBind(Intent intent) {
        Log.d(TAG, "KryvnoxVpnService onBind");
        return null;
    }

    @Override
    public void onDestroy() {
        super.onDestroy();
        Log.d(TAG, "KryvnoxVpnService onDestroy");
    }
}
