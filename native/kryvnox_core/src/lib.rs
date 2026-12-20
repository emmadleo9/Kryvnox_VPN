mod prober;
mod storage;
mod win_net;

use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::slice;

unsafe fn cstr_to_str<'a>(ptr: *const c_char) -> Option<&'a str> {
    if ptr.is_null() {
        return None;
    }
    CStr::from_ptr(ptr).to_str().ok()
}

fn into_c_string(s: String) -> *mut c_char {
    CString::new(s)
        .map(CString::into_raw)
        .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub unsafe extern "C" fn kryvnox_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        drop(CString::from_raw(ptr));
    }
}

#[no_mangle]
pub unsafe extern "C" fn kryvnox_storage_open(
    db_path: *const c_char,
    key_ptr: *const u8,
    key_len: usize,
) -> i64 {
    let Some(path) = cstr_to_str(db_path) else {
        return 0;
    };
    if key_ptr.is_null() || key_len != 32 {
        return 0;
    }
    let key = slice::from_raw_parts(key_ptr, key_len);
    storage::open_vault(path, key).unwrap_or(0)
}

#[no_mangle]
pub extern "C" fn kryvnox_storage_close(handle: i64) {
    storage::close_vault(handle);
}

#[no_mangle]
pub unsafe extern "C" fn kryvnox_storage_put_configs_batch(
    handle: i64,
    json_array: *const c_char,
) -> i32 {
    let Some(payload) = cstr_to_str(json_array) else {
        return -1;
    };
    match storage::put_configs_batch(handle, payload) {
        Ok(n) => n as i32,
        Err(_) => -1,
    }
}

#[no_mangle]
pub unsafe extern "C" fn kryvnox_storage_get_config(
    handle: i64,
    id: *const c_char,
) -> *mut c_char {
    let Some(id_str) = cstr_to_str(id) else {
        return std::ptr::null_mut();
    };
    match storage::get_config(handle, id_str) {
        Some(v) => into_c_string(v),
        None => std::ptr::null_mut(),
    }
}

#[no_mangle]
pub extern "C" fn kryvnox_storage_get_all_configs(handle: i64) -> *mut c_char {
    match storage::get_all_configs(handle) {
        Some(v) => into_c_string(v),
        None => std::ptr::null_mut(),
    }
}

#[no_mangle]
pub unsafe extern "C" fn kryvnox_storage_delete_config(handle: i64, id: *const c_char) -> i32 {
    let Some(id_str) = cstr_to_str(id) else {
        return 0;
    };
    if storage::delete_config(handle, id_str) {
        1
    } else {
        0
    }
}

#[no_mangle]
pub unsafe extern "C" fn kryvnox_storage_set_kv(
    handle: i64,
    key: *const c_char,
    value: *const c_char,
) -> i32 {
    let (Some(k), Some(v)) = (cstr_to_str(key), cstr_to_str(value)) else {
        return 0;
    };
    if storage::set_kv(handle, k, v) {
        1
    } else {
        0
    }
}

#[no_mangle]
pub unsafe extern "C" fn kryvnox_storage_get_kv(
    handle: i64,
    key: *const c_char,
) -> *mut c_char {
    let Some(k) = cstr_to_str(key) else {
        return std::ptr::null_mut();
    };
    match storage::get_kv(handle, k) {
        Some(v) => into_c_string(v),
        None => std::ptr::null_mut(),
    }
}

#[no_mangle]
pub unsafe extern "C" fn kryvnox_storage_delete_kv(handle: i64, key: *const c_char) -> i32 {
    let Some(k) = cstr_to_str(key) else {
        return 0;
    };
    if storage::delete_kv(handle, k) {
        1
    } else {
        0
    }
}

#[no_mangle]
pub extern "C" fn kryvnox_storage_get_all_kv(handle: i64) -> *mut c_char {
    match storage::get_all_kv(handle) {
        Some(v) => into_c_string(v),
        None => std::ptr::null_mut(),
    }
}

#[no_mangle]
pub extern "C" fn kryvnox_storage_wipe(handle: i64) -> i32 {
    if storage::wipe_vault(handle) {
        1
    } else {
        0
    }
}

#[no_mangle]
pub unsafe extern "C" fn kryvnox_probe_endpoints(
    targets_json: *const c_char,
    timeout_ms: u64,
    concurrency: usize,
) -> *mut c_char {
    let Some(targets) = cstr_to_str(targets_json) else {
        return std::ptr::null_mut();
    };
    match prober::probe_endpoints(targets, timeout_ms, concurrency) {
        Ok(res) => into_c_string(res),
        Err(_) => std::ptr::null_mut(),
    }
}

/// Concurrent TLS throughput probe. Returns "[{id, speedMbps}]" or null on
/// invalid input. Measured via a single TLS GET per target (rustls).
#[no_mangle]
pub unsafe extern "C" fn kryvnox_probe_speed(
    targets_json: *const c_char,
) -> *mut c_char {
    let Some(targets) = cstr_to_str(targets_json) else {
        return std::ptr::null_mut();
    };
    match prober::probe_speed(targets) {
        Ok(res) => into_c_string(res),
        Err(_) => std::ptr::null_mut(),
    }
}

#[no_mangle]
pub extern "C" fn kryvnox_win_is_elevated() -> i32 {
    if win_net::is_elevated() {
        1
    } else {
        0
    }
}

#[no_mangle]
pub unsafe extern "C" fn kryvnox_win_launch_elevated(
    exe_path: *const c_char,
    args: *const c_char,
) -> i32 {
    let (Some(exe), Some(a)) = (cstr_to_str(exe_path), cstr_to_str(args)) else {
        return 0;
    };
    win_net::launch_elevated(exe, a)
}

#[no_mangle]
pub unsafe extern "C" fn kryvnox_win_get_tun_stats(
    alias: *const c_char,
    out_rx: *mut u64,
    out_tx: *mut u64,
) -> i32 {
    let Some(a) = cstr_to_str(alias) else {
        return -1;
    };
    if out_rx.is_null() || out_tx.is_null() {
        return -1;
    }
    match win_net::get_tun_stats(a) {
        Ok((rx, tx)) => {
            *out_rx = rx;
            *out_tx = tx;
            0
        }
        Err(_) => -1,
    }
}

#[no_mangle]
pub unsafe extern "C" fn kryvnox_win_kill_switch_enable(
    tun_alias: *const c_char,
    server_ips_csv: *const c_char,
    block_ipv6: i32,
) -> i32 {
    let Some(alias) = cstr_to_str(tun_alias) else {
        return -1;
    };
    let ips = cstr_to_str(server_ips_csv).unwrap_or("");
    if win_net::enable_kill_switch(alias, ips, block_ipv6 != 0).is_ok() {
        0
    } else {
        -1
    }
}

#[no_mangle]
pub extern "C" fn kryvnox_win_kill_switch_disable() -> i32 {
    if win_net::disable_kill_switch().is_ok() {
        0
    } else {
        -1
    }
}

/// Adds a per-app WFP filter for [exe_path]. [block] != 0 blocks the
/// app's outbound traffic outright; 0 marks it permitted. Requires
/// Administrator. Returns 0 on success, -1 on failure.
#[no_mangle]
pub unsafe extern "C" fn kryvnox_win_app_rule_add(
    exe_path: *const c_char,
    block: i32,
) -> i32 {
    let Some(path) = cstr_to_str(exe_path) else {
        return -1;
    };
    if win_net::add_app_rule(path, block != 0).is_ok() {
        0
    } else {
        -1
    }
}

/// Removes every Kryvnox per-app WFP rule. Requires Administrator.
/// Returns 0 on success, -1 on failure.
#[no_mangle]
pub extern "C" fn kryvnox_win_app_rule_clear() -> i32 {
    if win_net::clear_app_rules().is_ok() {
        0
    } else {
        -1
    }
}

/// Protects hex-encoded bytes using Windows DPAPI (current user scope).
/// Returns a newly allocated hex string (free with `kryvnox_free_string`) or null.
#[no_mangle]
pub unsafe extern "C" fn kryvnox_win_dpapi_protect_hex(plain_hex: *const c_char) -> *mut c_char {
    let Some(s) = cstr_to_str(plain_hex) else {
        return std::ptr::null_mut();
    };
    match win_net::dpapi_protect_hex(s) {
        Ok(res) => into_c_string(res),
        Err(_) => std::ptr::null_mut(),
    }
}

/// Unprotects hex-encoded DPAPI ciphertext produced by `kryvnox_win_dpapi_protect_hex`.
/// Returns a newly allocated hex string (free with `kryvnox_free_string`) or null.
#[no_mangle]
pub unsafe extern "C" fn kryvnox_win_dpapi_unprotect_hex(blob_hex: *const c_char) -> *mut c_char {
    let Some(s) = cstr_to_str(blob_hex) else {
        return std::ptr::null_mut();
    };
    match win_net::dpapi_unprotect_hex(s) {
        Ok(res) => into_c_string(res),
        Err(_) => std::ptr::null_mut(),
    }
}
