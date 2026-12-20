package dev.kryvnox.vpn;

import android.content.Context;
import android.util.Base64;
import android.util.Log;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileReader;
import java.nio.charset.StandardCharsets;

import javax.crypto.Cipher;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;

/**
 * Reads the "auto-connect on boot" preference and the last-used tunnel
 * config from the app's sealed storage so the boot receiver can restore the
 * tunnel without launching Flutter.
 *
 * Storage layout (must match Dart CryptoService):
 *   <docsDir>/kryvnox_data/<key>.json = "KRYVNOX2:<kem>:<saltB64>:<ivB64>:<kemB64>:<ctB64>"
 * where ct is AES-256-GCM under a CEK = HKDF-SHA256(KEM shared secret,
 * salt, "kryvnox-pq-cek-v2") and kemBlob holds the ML-KEM ciphertext plus
 * decapsulation key, itself AES-GCM sealed under the master key.
 *
 * Re-implementing ML-KEM decapsulation in Java is out of scope; instead the
 * Dart side writes a dedicated BOOT mirror preference: a plain
 * AES-256-GCM envelope ("KRYVNOXBOOT:<ivB64>:<ctB64>") keyed by a 256-bit
 * key held in Android Keystore-protected FlutterSecureStorage, readable
 * from Java without any PQ machinery. See CryptoService.maintainBootMirror.
 */
public final class BootAutoConnect {
    public boolean enabled;
    public String config;
    public String engine;
    public boolean killSwitch = true;
    public boolean ipv6Block = true;
    public boolean doh = true;

    private static final String MAGIC = "KRYVNOXBOOT";
    private static final String PREF_NAME = "kryvnox_boot_prefs";
    private static final String KEY_NAME = "kryvnox_boot_key";
    private static final String TAG = "KryvnoxBootAutoConnect";

    /** Loads and decrypts the boot-mirror bundle, or null if unavailable. */
    public static BootAutoConnect load(Context context) {
        try {
            android.content.SharedPreferences prefs =
                    context.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE);
            if (!prefs.getBoolean("enabled", false)) {
                return null;
            }
            String envelope = prefs.getString("bundle", null);
            if (envelope == null) return null;

            byte[] key = readOrCreateKey(context);
            String json = decrypt(envelope, key);
            if (json == null) return null;

            org.json.JSONObject obj = new org.json.JSONObject(json);
            BootAutoConnect out = new BootAutoConnect();
            out.enabled = true;
            out.config = obj.optString("config", null);
            out.engine = obj.optString("engine", "wireguard");
            out.killSwitch = obj.optBoolean("killSwitch", true);
            out.ipv6Block = obj.optBoolean("ipv6Block", true);
            out.doh = obj.optBoolean("doh", true);
            if (out.config == null || out.config.trim().isEmpty()) return null;
            return out;
        } catch (Exception error) {
            Log.w(TAG, "Unable to load boot bundle: " + error.getMessage());
            return null;
        }
    }

    /** Called from Dart via MethodChannel to persist the mirror bundle. */
    public static void save(Context context, boolean enabled, String bundleJson) {
        try {
            android.content.SharedPreferences prefs =
                    context.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE);
            if (!enabled || bundleJson == null || bundleJson.trim().isEmpty()) {
                prefs.edit().clear().apply();
                return;
            }
            byte[] key = readOrCreateKey(context);
            String envelope = encrypt(bundleJson, key);
            prefs.edit()
                    .putBoolean("enabled", true)
                    .putString("bundle", envelope)
                    .apply();
        } catch (Exception error) {
            Log.w(TAG, "Unable to save boot bundle: " + error.getMessage());
        }
    }

    /**
     * AES-256 key wrapped by the Android Keystore: a random key is generated
     * once, encrypted with a non-exportable Keystore AES-GCM key, and only
     * the ciphertext is stored in app-private files. An attacker with a
     * filesystem backup gets ciphertext that cannot be unwrapped on another
     * device or as another app — unlike a raw key file.
     */
    private static byte[] readOrCreateKey(Context context) throws Exception {
        File keyFile = new File(context.getFilesDir(), KEY_NAME);
        if (keyFile.exists()) {
            return keystoreUnwrap(Base64.decode(readFile(keyFile), Base64.NO_WRAP));
        }

        byte[] key = new byte[32];
        new java.security.SecureRandom().nextBytes(key);
        byte[] wrapped = keystoreWrap(key);
        String encoded = Base64.encodeToString(wrapped, Base64.NO_WRAP);
        try (java.io.FileOutputStream out = new java.io.FileOutputStream(keyFile)) {
            out.write(encoded.getBytes(StandardCharsets.US_ASCII));
            out.getFD().sync();
        }
        return key;
    }

    private static final String KS_ALIAS = "kryvnox_boot_keystore";

    /** Returns (creating once) the non-exportable Keystore wrapping key. */
    private static javax.crypto.SecretKey keystoreKey() throws Exception {
        java.security.KeyStore ks = java.security.KeyStore.getInstance("AndroidKeyStore");
        ks.load(null);
        if (ks.containsAlias(KS_ALIAS)) {
            java.security.Key existing = ks.getKey(KS_ALIAS, null);
            if (existing instanceof javax.crypto.SecretKey) {
                return (javax.crypto.SecretKey) existing;
            }
        }

        android.security.keystore.KeyGenParameterSpec spec =
                new android.security.keystore.KeyGenParameterSpec.Builder(
                        KS_ALIAS,
                        android.security.keystore.KeyProperties.PURPOSE_ENCRYPT
                                | android.security.keystore.KeyProperties.PURPOSE_DECRYPT)
                        .setBlockModes(android.security.keystore.KeyProperties.BLOCK_MODE_GCM)
                        .setEncryptionPaddings(android.security.keystore.KeyProperties.ENCRYPTION_PADDING_NONE)
                        .setKeySize(256)
                        .setRandomizedEncryptionRequired(true)
                        .build();
        javax.crypto.KeyGenerator kg = javax.crypto.KeyGenerator.getInstance(
                android.security.keystore.KeyProperties.KEY_ALGORITHM_AES,
                "AndroidKeyStore");
        kg.init(spec);
        // generateKey returns null on some AndroidKeyStore versions; reload it.
        javax.crypto.SecretKey generated = kg.generateKey();
        if (generated != null) {
            return generated;
        }
        java.security.Key k = ks.getKey(KS_ALIAS, null);
        if (k instanceof javax.crypto.SecretKey) {
            return (javax.crypto.SecretKey) k;
        }
        throw new IllegalStateException("Keystore key unavailable");
    }

    /** Randomized GCM wrap: output = iv(12) || ct+tag. */
    private static byte[] keystoreWrap(byte[] plain) throws Exception {
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.ENCRYPT_MODE, keystoreKey());
        byte[] iv = cipher.getIV();
        byte[] ct = cipher.doFinal(plain);
        byte[] out = new byte[iv.length + ct.length];
        System.arraycopy(iv, 0, out, 0, iv.length);
        System.arraycopy(ct, 0, out, iv.length, ct.length);
        return out;
    }

    private static byte[] keystoreUnwrap(byte[] blob) throws Exception {
        if (blob.length <= 12 + 16) throw new IllegalArgumentException("bad blob");
        byte[] iv = new byte[12];
        System.arraycopy(blob, 0, iv, 0, 12);
        byte[] ct = new byte[blob.length - 12];
        System.arraycopy(blob, 12, ct, 0, ct.length);
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.DECRYPT_MODE, keystoreKey(),
                new GCMParameterSpec(128, iv));
        return cipher.doFinal(ct);
    }

    private static String readFile(File f) throws Exception {
        StringBuilder sb = new StringBuilder();
        try (BufferedReader r = new BufferedReader(new FileReader(f))) {
            String line;
            while ((line = r.readLine()) != null) sb.append(line);
        }
        return sb.toString();
    }

    /** AES-256-GCM: "KRYVNOXBOOT:<ivB64>:<ctB64(ct||tag)>". */
    private static String encrypt(String plaintext, byte[] key) throws Exception {
        byte[] iv = new byte[12];
        new java.security.SecureRandom().nextBytes(iv);
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.ENCRYPT_MODE, new SecretKeySpec(key, "AES"),
                new GCMParameterSpec(128, iv));
        byte[] ct = cipher.doFinal(plaintext.getBytes(StandardCharsets.UTF_8));
        return MAGIC + ":" + Base64.encodeToString(iv, Base64.NO_WRAP)
                + ":" + Base64.encodeToString(ct, Base64.NO_WRAP);
    }

    private static String decrypt(String envelope, byte[] key) throws Exception {
        if (!envelope.startsWith(MAGIC + ":")) return null;
        String[] parts = envelope.split(":");
        if (parts.length != 3) return null;
        byte[] iv = Base64.decode(parts[1], Base64.NO_WRAP);
        byte[] ct = Base64.decode(parts[2], Base64.NO_WRAP);
        if (iv.length != 12 || ct.length <= 16) return null;
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.DECRYPT_MODE, new SecretKeySpec(key, "AES"),
                new GCMParameterSpec(128, iv));
        byte[] plain = cipher.doFinal(ct);
        return new String(plain, StandardCharsets.UTF_8);
    }
}
