use aes_gcm::aead::{Aead, KeyInit};
use aes_gcm::{Aes256Gcm, Key, Nonce};
use once_cell::sync::Lazy;
use rand::rngs::OsRng;
use rand::RngCore;
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::{Arc, Mutex};

struct VaultInner {
    conn: Mutex<Connection>,
    cipher: Aes256Gcm,
}

static VAULTS: Lazy<Mutex<HashMap<i64, Arc<VaultInner>>>> =
    Lazy::new(|| Mutex::new(HashMap::new()));
static NEXT_HANDLE: AtomicI64 = AtomicI64::new(1);

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ConfigInput {
    pub id: String,
    pub protocol: String,
    pub country: String,
    pub ping_ms: i64,
    pub reputation_score: i64,
    pub fail_count: i64,
    pub last_seen: String,
    pub is_warm_pool: bool,
    pub raw_json: String,
}

#[derive(Serialize)]
struct SealedRow {
    nonce: [u8; 12],
    ciphertext: Vec<u8>,
}

fn seal(cipher: &Aes256Gcm, plaintext: &[u8]) -> Result<SealedRow, String> {
    let mut nonce_bytes = [0u8; 12];
    OsRng.fill_bytes(&mut nonce_bytes);
    let nonce = Nonce::from_slice(&nonce_bytes);
    let ciphertext = cipher
        .encrypt(nonce, plaintext)
        .map_err(|e| format!("encrypt failed: {e}"))?;
    Ok(SealedRow {
        nonce: nonce_bytes,
        ciphertext,
    })
}

fn open_sealed(cipher: &Aes256Gcm, nonce_bytes: &[u8], ciphertext: &[u8]) -> Option<String> {
    if nonce_bytes.len() != 12 || ciphertext.is_empty() {
        return None;
    }
    let nonce = Nonce::from_slice(nonce_bytes);
    let plain = cipher.decrypt(nonce, ciphertext).ok()?;
    String::from_utf8(plain).ok()
}

pub fn open_vault(db_path: &str, key_bytes: &[u8]) -> Result<i64, String> {
    if key_bytes.len() != 32 {
        return Err("master key must be 32 bytes".to_string());
    }
    let conn = Connection::open(db_path).map_err(|e| format!("sqlite open: {e}"))?;
    conn.execute_batch(
        "PRAGMA journal_mode = WAL;
         PRAGMA synchronous = NORMAL;
         PRAGMA temp_store = MEMORY;
         CREATE TABLE IF NOT EXISTS vpn_configs (
             id TEXT PRIMARY KEY,
             protocol TEXT NOT NULL,
             country TEXT NOT NULL,
             ping_ms INTEGER NOT NULL,
             reputation INTEGER NOT NULL,
             fail_count INTEGER NOT NULL,
             last_seen TEXT NOT NULL,
             is_warm INTEGER NOT NULL,
             nonce BLOB NOT NULL,
             ciphertext BLOB NOT NULL
         );
         CREATE INDEX IF NOT EXISTS idx_configs_rank
             ON vpn_configs(fail_count, reputation DESC, ping_ms ASC);
         CREATE INDEX IF NOT EXISTS idx_configs_protocol
             ON vpn_configs(protocol);
         CREATE TABLE IF NOT EXISTS kv_store (
             key TEXT PRIMARY KEY,
             nonce BLOB NOT NULL,
             ciphertext BLOB NOT NULL
         );",
    )
    .map_err(|e| format!("sqlite schema: {e}"))?;

    let key = Key::<Aes256Gcm>::from_slice(key_bytes);
    let cipher = Aes256Gcm::new(key);
    let handle = NEXT_HANDLE.fetch_add(1, Ordering::Relaxed);
    let vault = Arc::new(VaultInner {
        conn: Mutex::new(conn),
        cipher,
    });
    VAULTS
        .lock()
        .map_err(|_| "vault registry poisoned".to_string())?
        .insert(handle, vault);
    Ok(handle)
}

fn get_vault(handle: i64) -> Option<Arc<VaultInner>> {
    VAULTS.lock().ok()?.get(&handle).cloned()
}

pub fn close_vault(handle: i64) {
    if let Ok(mut map) = VAULTS.lock() {
        map.remove(&handle);
    }
}

pub fn put_configs_batch(handle: i64, json_array: &str) -> Result<usize, String> {
    let vault = get_vault(handle).ok_or_else(|| "invalid vault handle".to_string())?;
    let items: Vec<ConfigInput> =
        serde_json::from_str(json_array).map_err(|e| format!("json decode: {e}"))?;

    let mut conn = vault.conn.lock().map_err(|_| "db lock poisoned".to_string())?;
    let tx = conn.transaction().map_err(|e| format!("tx begin: {e}"))?;
    let mut count = 0usize;

    {
        let mut stmt = tx
            .prepare_cached(
                "INSERT INTO vpn_configs
                    (id, protocol, country, ping_ms, reputation, fail_count, last_seen, is_warm, nonce, ciphertext)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)
                 ON CONFLICT(id) DO UPDATE SET
                    protocol=excluded.protocol,
                    country=excluded.country,
                    ping_ms=excluded.ping_ms,
                    reputation=excluded.reputation,
                    fail_count=excluded.fail_count,
                    last_seen=excluded.last_seen,
                    is_warm=excluded.is_warm,
                    nonce=excluded.nonce,
                    ciphertext=excluded.ciphertext",
            )
            .map_err(|e| format!("prepare: {e}"))?;

        for item in items {
            let sealed = seal(&vault.cipher, item.raw_json.as_bytes())?;
            stmt.execute(params![
                item.id,
                item.protocol,
                item.country,
                item.ping_ms,
                item.reputation_score,
                item.fail_count,
                item.last_seen,
                if item.is_warm_pool { 1i64 } else { 0i64 },
                sealed.nonce.as_slice(),
                sealed.ciphertext.as_slice(),
            ])
            .map_err(|e| format!("insert: {e}"))?;
            count += 1;
        }
    }

    tx.commit().map_err(|e| format!("tx commit: {e}"))?;
    Ok(count)
}

pub fn get_config(handle: i64, id: &str) -> Option<String> {
    let vault = get_vault(handle)?;
    let conn = vault.conn.lock().ok()?;
    let row: Option<(Vec<u8>, Vec<u8>)> = conn
        .query_row(
            "SELECT nonce, ciphertext FROM vpn_configs WHERE id = ?1",
            params![id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()
        .ok()?;
    let (nonce, ct) = row?;
    open_sealed(&vault.cipher, &nonce, &ct)
}

pub fn get_all_configs(handle: i64) -> Option<String> {
    let vault = get_vault(handle)?;
    let conn = vault.conn.lock().ok()?;
    let mut stmt = conn
        .prepare_cached(
            "SELECT nonce, ciphertext FROM vpn_configs
             ORDER BY reputation DESC, ping_ms ASC",
        )
        .ok()?;
    let rows = stmt
        .query_map([], |r| Ok((r.get::<_, Vec<u8>>(0)?, r.get::<_, Vec<u8>>(1)?)))
        .ok()?;

    let mut out = String::from("[");
    let mut first = true;
    for row in rows.flatten() {
        if let Some(json_str) = open_sealed(&vault.cipher, &row.0, &row.1) {
            if !first {
                out.push(',');
            }
            out.push_str(&json_str);
            first = false;
        }
    }
    out.push(']');
    Some(out)
}

pub fn delete_config(handle: i64, id: &str) -> bool {
    let Some(vault) = get_vault(handle) else {
        return false;
    };
    let Ok(conn) = vault.conn.lock() else {
        return false;
    };
    conn.execute("DELETE FROM vpn_configs WHERE id = ?1", params![id])
        .is_ok()
}

pub fn set_kv(handle: i64, key: &str, value: &str) -> bool {
    let Some(vault) = get_vault(handle) else {
        return false;
    };
    let Ok(sealed) = seal(&vault.cipher, value.as_bytes()) else {
        return false;
    };
    let Ok(conn) = vault.conn.lock() else {
        return false;
    };
    conn.execute(
        "INSERT INTO kv_store (key, nonce, ciphertext) VALUES (?1, ?2, ?3)
         ON CONFLICT(key) DO UPDATE SET nonce=excluded.nonce, ciphertext=excluded.ciphertext",
        params![key, sealed.nonce.as_slice(), sealed.ciphertext.as_slice()],
    )
    .is_ok()
}

pub fn get_kv(handle: i64, key: &str) -> Option<String> {
    let vault = get_vault(handle)?;
    let conn = vault.conn.lock().ok()?;
    let row: Option<(Vec<u8>, Vec<u8>)> = conn
        .query_row(
            "SELECT nonce, ciphertext FROM kv_store WHERE key = ?1",
            params![key],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()
        .ok()?;
    let (nonce, ct) = row?;
    open_sealed(&vault.cipher, &nonce, &ct)
}

pub fn delete_kv(handle: i64, key: &str) -> bool {
    let Some(vault) = get_vault(handle) else {
        return false;
    };
    let Ok(conn) = vault.conn.lock() else {
        return false;
    };
    conn.execute("DELETE FROM kv_store WHERE key = ?1", params![key])
        .is_ok()
}

pub fn get_all_kv(handle: i64) -> Option<String> {
    let vault = get_vault(handle)?;
    let conn = vault.conn.lock().ok()?;
    let mut stmt = conn
        .prepare_cached("SELECT key, nonce, ciphertext FROM kv_store")
        .ok()?;
    let rows = stmt
        .query_map([], |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, Vec<u8>>(1)?,
                r.get::<_, Vec<u8>>(2)?,
            ))
        })
        .ok()?;
    let mut map = serde_json::Map::new();
    for row in rows.flatten() {
        if let Some(val) = open_sealed(&vault.cipher, &row.1, &row.2) {
            map.insert(row.0, serde_json::Value::String(val));
        }
    }
    serde_json::to_string(&map).ok()
}

pub fn wipe_vault(handle: i64) -> bool {
    let Some(vault) = get_vault(handle) else {
        return false;
    };
    let Ok(conn) = vault.conn.lock() else {
        return false;
    };
    conn.execute_batch("DELETE FROM vpn_configs; DELETE FROM kv_store; VACUUM;")
        .is_ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn vault_kv_round_trip_and_get_all() {
        let key = [7u8; 32];
        let handle = open_vault(":memory:", &key).expect("open memory vault");
        assert!(set_kv(handle, "pref_a", "1"));
        assert!(set_kv(handle, "custom_key", "hello"));
        assert_eq!(get_kv(handle, "pref_a").as_deref(), Some("1"));

        let all_json = get_all_kv(handle).expect("get_all_kv");
        let map: serde_json::Value = serde_json::from_str(&all_json).expect("valid json");
        assert_eq!(map["pref_a"], "1");
        assert_eq!(map["custom_key"], "hello");

        assert!(delete_kv(handle, "pref_a"));
        assert!(get_kv(handle, "pref_a").is_none());
        assert!(wipe_vault(handle));
        assert_eq!(get_all_kv(handle).as_deref(), Some("{}"));
        close_vault(handle);
    }

    #[test]
    fn vault_configs_batch_round_trip() {
        let key = [9u8; 32];
        let handle = open_vault(":memory:", &key).expect("open memory vault");
        let payload = r#"[{"id":"c1","protocol":"wireguard","country":"DE","pingMs":42,"reputationScore":90,"failCount":0,"lastSeen":"2026-01-01T00:00:00Z","isWarmPool":true,"rawJson":"{\"id\":\"c1\"}"}]"#;
        assert_eq!(put_configs_batch(handle, payload).expect("batch"), 1);
        assert_eq!(get_config(handle, "c1").as_deref(), Some(r#"{"id":"c1"}"#));
        assert_eq!(
            get_all_configs(handle).as_deref(),
            Some(r#"[{"id":"c1"}]"#)
        );
        assert!(delete_config(handle, "c1"));
        assert!(get_config(handle, "c1").is_none());
        close_vault(handle);
    }
}
