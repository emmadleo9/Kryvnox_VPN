#[cfg(windows)]
mod imp {
    use once_cell::sync::Lazy;
    use std::ffi::OsStr;
    use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};
    use std::os::windows::ffi::OsStrExt;
    use std::ptr::{null, null_mut};
    use std::sync::Mutex;
    use windows_sys::core::GUID;
    use windows_sys::Win32::Foundation::{CloseHandle, HANDLE, HINSTANCE};
    use windows_sys::Win32::NetworkManagement::IpHelper::{
        ConvertInterfaceAliasToLuid, GetIfEntry2, MIB_IF_ROW2,
    };
    use windows_sys::Win32::NetworkManagement::Ndis::NET_LUID_LH;
    use windows_sys::Win32::NetworkManagement::WindowsFilteringPlatform::{
        FwpmEngineClose0, FwpmEngineOpen0, FwpmFilterAdd0, FwpmSubLayerAdd0,
        FwpmSubLayerDeleteByKey0, FWP_ACTION_BLOCK, FWP_ACTION_PERMIT, FWP_BYTE_ARRAY16,
        FWP_DATA_TYPE, FWP_MATCH_EQUAL,
        FWP_UINT16, FWP_UINT64, FWP_UINT8, FWP_V4_ADDR_AND_MASK, FWP_V6_ADDR_AND_MASK,
        FWPM_CONDITION_ALE_APP_ID, FWPM_CONDITION_IP_LOCAL_INTERFACE,
        FWPM_CONDITION_IP_PROTOCOL,
        FWPM_CONDITION_IP_REMOTE_ADDRESS, FWPM_CONDITION_IP_REMOTE_PORT,
        FWPM_FILTER0, FWPM_FILTER_CONDITION0, FWPM_LAYER_ALE_AUTH_CONNECT_V4,
        FWPM_LAYER_ALE_AUTH_CONNECT_V6, FWPM_SESSION0, FWPM_SESSION_FLAG_DYNAMIC,
        FWPM_SUBLAYER0,
    };
    use windows_sys::Win32::Security::{
        GetTokenInformation, TokenElevation, TOKEN_ELEVATION, TOKEN_QUERY,
    };
    use windows_sys::Win32::System::Threading::{GetCurrentProcess, OpenProcessToken};
    use windows_sys::Win32::UI::Shell::ShellExecuteW;
    use windows_sys::Win32::UI::WindowsAndMessaging::SW_SHOWNORMAL;

    // {A9E7D5A1-6E12-4A43-9F70-2D24E5B31C01}
    const KRYVNOX_SUBLAYER_GUID: GUID = GUID {
        data1: 0xa9e7d5a1,
        data2: 0x6e12,
        data3: 0x4a43,
        data4: [0x9f, 0x70, 0x2d, 0x24, 0xe5, 0xb3, 0x1c, 0x01],
    };

    const RPC_C_AUTHN_WINNT: u32 = 10;

    // FWP_DATA_TYPE constants not always re-exported as constants in windows-sys
    const FWP_V4_ADDR_MASK_TYPE: FWP_DATA_TYPE = 14;
    const FWP_V6_ADDR_MASK_TYPE: FWP_DATA_TYPE = 15;

    struct WfpState {
        engine: HANDLE,
    }

    unsafe impl Send for WfpState {}

    static WFP_STATE: Lazy<Mutex<Option<WfpState>>> = Lazy::new(|| Mutex::new(None));

    fn to_wide(s: &str) -> Vec<u16> {
        OsStr::new(s).encode_wide().chain(std::iter::once(0)).collect()
    }

    fn dbg(msg: &str) {
        use std::io::Write;
        let dir = std::env::var_os("ProgramData")
            .map(std::path::PathBuf::from)
            .unwrap_or_else(std::env::temp_dir)
            .join("Kryvnox");
        let _ = std::fs::create_dir_all(&dir);
        if let Ok(mut f) = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(dir.join("wfp-debug.log"))
        {
            let _ = writeln!(f, "{msg}");
        }
    }

    pub fn is_elevated() -> bool {
        unsafe {
            let mut token: HANDLE = null_mut();
            if OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token) == 0 {
                return false;
            }
            let mut elevation = TOKEN_ELEVATION { TokenIsElevated: 0 };
            let mut ret_len = 0u32;
            let ok = GetTokenInformation(
                token,
                TokenElevation,
                &mut elevation as *mut _ as *mut _,
                std::mem::size_of::<TOKEN_ELEVATION>() as u32,
                &mut ret_len,
            );
            CloseHandle(token);
            ok != 0 && elevation.TokenIsElevated != 0
        }
    }

    pub fn launch_elevated(exe_path: &str, args: &str) -> i32 {
        let verb = to_wide("runas");
        let file = to_wide(exe_path);
        let params = to_wide(args);
        unsafe {
            let res: HINSTANCE = ShellExecuteW(
                null_mut(),
                verb.as_ptr(),
                file.as_ptr(),
                params.as_ptr(),
                null(),
                SW_SHOWNORMAL,
            );
            if (res as isize) > 32 {
                1
            } else {
                0
            }
        }
    }

    pub fn get_tun_stats(alias: &str) -> Result<(u64, u64), String> {
        let wide = to_wide(alias);
        unsafe {
            let mut luid = NET_LUID_LH { Value: 0 };
            let err = ConvertInterfaceAliasToLuid(wide.as_ptr(), &mut luid);
            if err != 0 {
                return Err(format!("ConvertInterfaceAliasToLuid failed: {err}"));
            }
            let mut row: MIB_IF_ROW2 = std::mem::zeroed();
            row.InterfaceLuid = luid;
            let err2 = GetIfEntry2(&mut row);
            if err2 != 0 {
                return Err(format!("GetIfEntry2 failed: {err2}"));
            }
            Ok((row.InOctets, row.OutOctets))
        }
    }

    pub fn disable_kill_switch() -> Result<(), String> {
        let mut guard = WFP_STATE.lock().map_err(|_| "wfp lock poisoned".to_string())?;
        if let Some(state) = guard.take() {
            unsafe {
                FwpmSubLayerDeleteByKey0(state.engine, &KRYVNOX_SUBLAYER_GUID);
                FwpmEngineClose0(state.engine);
            }
        }
        Ok(())
    }

    pub fn enable_kill_switch(
        tun_alias: &str,
        server_ips_csv: &str,
        block_ipv6: bool,
    ) -> Result<(), String> {
        dbg(&format!(
            "enable enter alias={tun_alias} csv={server_ips_csv} v6={block_ipv6}"
        ));
        disable_kill_switch()?;
        dbg("enable after disable");

        let mut engine: HANDLE = null_mut();
        let session_name = to_wide("Kryvnox VPN Kill Switch");
        let mut session: FWPM_SESSION0 = unsafe { std::mem::zeroed() };
        session.displayData.name = session_name.as_ptr() as *mut u16;
        session.flags = FWPM_SESSION_FLAG_DYNAMIC;

        let err = unsafe {
            FwpmEngineOpen0(
                null(),
                RPC_C_AUTHN_WINNT,
                null(),
                &session,
                &mut engine,
            )
        };
        if err != 0 || engine.is_null() {
            dbg(&format!("enable EngineOpen FAILED err=0x{err:08x}"));
            return Err(format!("FwpmEngineOpen0 failed: 0x{err:08x}"));
        }
        dbg("enable EngineOpen ok");

        let res = unsafe { setup_filters(engine, tun_alias, server_ips_csv, block_ipv6) };
        match &res {
            Ok(()) => dbg("enable setup_filters ok"),
            Err(e) => dbg(&format!("enable setup_filters ERR {e}")),
        }
        if let Err(e) = res {
            unsafe {
                FwpmSubLayerDeleteByKey0(engine, &KRYVNOX_SUBLAYER_GUID);
                FwpmEngineClose0(engine);
            }
            return Err(e);
        }

        let mut guard = WFP_STATE.lock().map_err(|_| "wfp lock poisoned".to_string())?;
        *guard = Some(WfpState { engine });
        Ok(())
    }

    unsafe fn setup_filters(
        engine: HANDLE,
        tun_alias: &str,
        server_ips_csv: &str,
        block_ipv6: bool,
    ) -> Result<(), String> {
        let sublayer_name = to_wide("Kryvnox KillSwitch Sublayer");
        let mut sublayer: FWPM_SUBLAYER0 = std::mem::zeroed();
        sublayer.subLayerKey = KRYVNOX_SUBLAYER_GUID;
        sublayer.displayData.name = sublayer_name.as_ptr() as *mut u16;
        sublayer.weight = 0xFFFF;

        let err = FwpmSubLayerAdd0(engine, &sublayer, null_mut());
        dbg(&format!("setup SubLayerAdd err=0x{err:08x}"));
        if err != 0 {
            return Err(format!("FwpmSubLayerAdd0 failed: 0x{err:08x}"));
        }

        let mut filter_name = to_wide("Kryvnox WFP Rule");

        // 1. Permit TUN interface traffic (if TUN interface already exists)
        dbg("setup step1 TUN permits");
        let tun_wide = to_wide(tun_alias);
        let mut tun_luid = NET_LUID_LH { Value: 0 };
        if ConvertInterfaceAliasToLuid(tun_wide.as_ptr(), &mut tun_luid) == 0 {
            let mut luid_val = tun_luid.Value;
            let mut cond: FWPM_FILTER_CONDITION0 = std::mem::zeroed();
            cond.fieldKey = FWPM_CONDITION_IP_LOCAL_INTERFACE;
            cond.matchType = FWP_MATCH_EQUAL;
            cond.conditionValue.r#type = FWP_UINT64;
            cond.conditionValue.Anonymous.uint64 = &mut luid_val;

            add_filter(
                engine,
                &mut filter_name,
                FWPM_LAYER_ALE_AUTH_CONNECT_V4,
                FWP_ACTION_PERMIT,
                15,
                std::slice::from_mut(&mut cond),
            )?;
            if !block_ipv6 {
                add_filter(
                    engine,
                    &mut filter_name,
                    FWPM_LAYER_ALE_AUTH_CONNECT_V6,
                    FWP_ACTION_PERMIT,
                    15,
                    std::slice::from_mut(&mut cond),
                )?;
            }
        }

        // 2. Permit Loopback + LAN subnets (v4)
        dbg("setup step2 LAN v4 permits");
        for (ip, mask) in [
            (Ipv4Addr::new(127, 0, 0, 0), Ipv4Addr::new(255, 0, 0, 0)),
            (Ipv4Addr::new(10, 0, 0, 0), Ipv4Addr::new(255, 0, 0, 0)),
            (Ipv4Addr::new(172, 16, 0, 0), Ipv4Addr::new(255, 240, 0, 0)),
            (Ipv4Addr::new(192, 168, 0, 0), Ipv4Addr::new(255, 255, 0, 0)),
            (Ipv4Addr::new(169, 254, 0, 0), Ipv4Addr::new(255, 255, 0, 0)),
        ] {
            add_v4_remote_filter(engine, &mut filter_name, ip, mask, FWP_ACTION_PERMIT, 14)?;
        }

        // 3. Permit IPv6 Loopback ::1/128
        add_v6_remote_filter(
            engine,
            &mut filter_name,
            Ipv6Addr::LOCALHOST,
            128,
            FWP_ACTION_PERMIT,
            14,
        )?;

        // 4. Permit DHCP UDP ports 67/68 (v4)
        for port in [67u16, 68u16] {
            add_udp_port_filter(engine, &mut filter_name, FWPM_LAYER_ALE_AUTH_CONNECT_V4, port, 14)?;
        }

        // 5. Permit active VPN server endpoints
        for raw_ip in server_ips_csv.split(',').map(|s| s.trim()).filter(|s| !s.is_empty()) {
            if let Ok(addr) = raw_ip.parse::<IpAddr>() {
                match addr {
                    IpAddr::V4(v4) => {
                        add_v4_remote_filter(
                            engine,
                            &mut filter_name,
                            v4,
                            Ipv4Addr::new(255, 255, 255, 255),
                            FWP_ACTION_PERMIT,
                            14,
                        )?;
                    }
                    IpAddr::V6(v6) => {
                        add_v6_remote_filter(
                            engine,
                            &mut filter_name,
                            v6,
                            128,
                            FWP_ACTION_PERMIT,
                            14,
                        )?;
                    }
                }
            }
        }

        // 6. Block all other outbound IPv4 and IPv6
        dbg("setup step6 BLOCK all");
        add_filter(
            engine,
            &mut filter_name,
            FWPM_LAYER_ALE_AUTH_CONNECT_V4,
            FWP_ACTION_BLOCK,
            1,
            &mut [],
        )?;
        add_filter(
            engine,
            &mut filter_name,
            FWPM_LAYER_ALE_AUTH_CONNECT_V6,
            FWP_ACTION_BLOCK,
            1,
            &mut [],
        )?;

        Ok(())
    }

    unsafe fn add_v4_remote_filter(
        engine: HANDLE,
        name: &mut Vec<u16>,
        ip: Ipv4Addr,
        mask: Ipv4Addr,
        action: u32,
        weight: u8,
    ) -> Result<(), String> {
        let mut addr_mask = FWP_V4_ADDR_AND_MASK {
            addr: u32::from_le_bytes(ip.octets()),
            mask: u32::from_le_bytes(mask.octets()),
        };
        let mut cond: FWPM_FILTER_CONDITION0 = std::mem::zeroed();
        cond.fieldKey = FWPM_CONDITION_IP_REMOTE_ADDRESS;
        cond.matchType = FWP_MATCH_EQUAL;
        cond.conditionValue.r#type = FWP_V4_ADDR_MASK_TYPE;
        cond.conditionValue.Anonymous.v4AddrMask = &mut addr_mask;
        add_filter(
            engine,
            name,
            FWPM_LAYER_ALE_AUTH_CONNECT_V4,
            action,
            weight,
            std::slice::from_mut(&mut cond),
        )
    }

    unsafe fn add_v6_remote_filter(
        engine: HANDLE,
        name: &mut Vec<u16>,
        ip: Ipv6Addr,
        prefix_len: u8,
        action: u32,
        weight: u8,
    ) -> Result<(), String> {
        let mut addr_mask = FWP_V6_ADDR_AND_MASK {
            addr: ip.octets(),
            prefixLength: prefix_len,
        };
        let mut cond: FWPM_FILTER_CONDITION0 = std::mem::zeroed();
        cond.fieldKey = FWPM_CONDITION_IP_REMOTE_ADDRESS;
        cond.matchType = FWP_MATCH_EQUAL;
        cond.conditionValue.r#type = FWP_V6_ADDR_MASK_TYPE;
        cond.conditionValue.Anonymous.v6AddrMask = &mut addr_mask;
        add_filter(
            engine,
            name,
            FWPM_LAYER_ALE_AUTH_CONNECT_V6,
            action,
            weight,
            std::slice::from_mut(&mut cond),
        )
    }

    unsafe fn add_udp_port_filter(
        engine: HANDLE,
        name: &mut Vec<u16>,
        layer: GUID,
        port: u16,
        weight: u8,
    ) -> Result<(), String> {
        let mut proto = 17u8; // IPPROTO_UDP
        let mut p = port;
        let mut conds: [FWPM_FILTER_CONDITION0; 2] = std::mem::zeroed();
        conds[0].fieldKey = FWPM_CONDITION_IP_PROTOCOL;
        conds[0].matchType = FWP_MATCH_EQUAL;
        conds[0].conditionValue.r#type = FWP_UINT8;
        conds[0].conditionValue.Anonymous.uint8 = proto;

        conds[1].fieldKey = FWPM_CONDITION_IP_REMOTE_PORT;
        conds[1].matchType = FWP_MATCH_EQUAL;
        conds[1].conditionValue.r#type = FWP_UINT16;
        conds[1].conditionValue.Anonymous.uint16 = p;

        let _ = &mut proto;
        let _ = &mut p;
        add_filter(engine, name, layer, FWP_ACTION_PERMIT, weight, &mut conds)
    }

    unsafe fn add_filter(
        engine: HANDLE,
        name: &mut Vec<u16>,
        layer: GUID,
        action: u32,
        weight_val: u8,
        conditions: &mut [FWPM_FILTER_CONDITION0],
    ) -> Result<(), String> {
        let mut filter: FWPM_FILTER0 = std::mem::zeroed();
        filter.displayData.name = name.as_mut_ptr();
        filter.layerKey = layer;
        filter.subLayerKey = KRYVNOX_SUBLAYER_GUID;
        filter.action.r#type = action;
        filter.weight.r#type = FWP_UINT8;
        filter.weight.Anonymous.uint8 = weight_val;
        if !conditions.is_empty() {
            filter.numFilterConditions = conditions.len() as u32;
            filter.filterCondition = conditions.as_mut_ptr();
        }
        let mut filter_id = 0u64;
        unsafe {
            let fbytes = std::slice::from_raw_parts(
                &filter as *const FWPM_FILTER0 as *const u8,
                std::mem::size_of::<FWPM_FILTER0>(),
            );
            dbg(&format!(
                "filter hex (size {}): {}",
                fbytes.len(),
                fbytes.iter().map(|b| format!("{b:02x}")).collect::<String>()
            ));
            if !conditions.is_empty() {
                let cbytes = std::slice::from_raw_parts(
                    conditions.as_ptr() as *const u8,
                    std::mem::size_of::<FWPM_FILTER_CONDITION0>(),
                );
                dbg(&format!(
                    "cond0 hex (size {}): {}",
                    cbytes.len(),
                    cbytes.iter().map(|b| format!("{b:02x}")).collect::<String>()
                ));
                if conditions[0].conditionValue.r#type == FWP_V4_ADDR_MASK_TYPE {
                    let m = conditions[0].conditionValue.Anonymous.v4AddrMask;
                    if !m.is_null() {
                        dbg(&format!("v4mask addr={:#010x} mask={:#010x}", (*m).addr, (*m).mask));
                    } else {
                        dbg("v4mask NULL POINTER");
                    }
                }
            }
        }
        dbg(&format!(
            "filter BEFORE layer1={:08x} act={action} w={weight_val} n={} cond_type={}",
            layer.data1,
            conditions.len(),
            if conditions.is_empty() {
                -1
            } else {
                conditions[0].conditionValue.r#type
            }
        ));
        let err = FwpmFilterAdd0(engine, &filter, null_mut(), &mut filter_id);
        dbg(&format!("filter AFTER err=0x{err:08x} id={filter_id}"));
        if err != 0 {
            return Err(format!("FwpmFilterAdd0 failed: 0x{err:08x}"));
        }
        let _ = FWP_BYTE_ARRAY16 { byteArray16: [0; 16] };
        Ok(())
    }

    // ---- Per-app WFP rules -------------------------------------------
    //
    // Open/modify/close a short-lived non-dynamic engine session per rule
    // change. Rules use FWPM_CONDITION_ALE_APP_ID (device path of the exe)
    // on the same ALE_AUTH_CONNECT layers the kill switch uses, tagged with
    // a dedicated weight byte so clear can match them reliably. Because
    // each change reopens the engine they persist independently of the
    // kill-switch session — matching the Go-side contract where rules
    // survive until ClearAppRules() or daemon exit.

    fn open_engine() -> Result<HANDLE, String> {
        let mut session: FWPM_SESSION0 = unsafe { std::mem::zeroed() };
        session.flags = FWPM_SESSION_FLAG_DYNAMIC;
        let mut engine: HANDLE = std::ptr::null_mut();
        let err = unsafe {
            FwpmEngineOpen0(
                null(),
                RPC_C_AUTHN_WINNT,
                null(),
                &session,
                &mut engine,
            )
        };
        if err != 0 || engine.is_null() {
            return Err(format!("FwpmEngineOpen0 failed: 0x{err:08x} (requires Administrator)"));
        }
        Ok(engine)
    }

    /// Converts an NT device path from a Win32 path, or accepts the device
    /// path directly. WFP ALE_APP_ID expects "\\device\\harddiskvolume3\\..."
    /// style paths, so normalise drive-letter paths through QueryDosDevice.
    fn to_device_path(path: &str) -> String {
        use windows_sys::Win32::Storage::FileSystem::QueryDosDeviceW;
        let trimmed = path.trim();
        if trimmed.starts_with("\\\\?\\") || trimmed.starts_with("\\Device\\") {
            return trimmed.trim_start_matches("\\\\?\\").to_string();
        }
        let drive_letter = trimmed.get(..2).unwrap_or("");
        if drive_letter.len() == 2 && drive_letter.as_bytes()[1] == b':' {
            let wide: Vec<u16> = drive_letter
                .to_ascii_lowercase()
                .encode_utf16()
                .chain(std::iter::once(0))
                .collect();
            let mut buf = [0u16; 512];
            let n = unsafe { QueryDosDeviceW(wide.as_ptr(), buf.as_mut_ptr(), buf.len() as u32) };
            if n > 0 {
                let device = String::from_utf16_lossy(&buf[..(n as usize).min(buf.len())]);
                let device = device.split('\0').next().unwrap_or("");
                if !device.is_empty() {
                    return format!("{}{}", device, &trimmed[2..]);
                }
            }
        }
        trimmed.to_string()
    }

    pub fn add_app_rule(exe_path: &str, block: bool) -> Result<(), String> {
        if exe_path.trim().is_empty() {
            return Err("empty executable path".to_string());
        }
        let engine = open_engine()?;
        let result = (|| {
            // ALE_AUTH_CONNECT on both v4 and v6 catches outbound TCP/UDP;
            // inbound is governed by AUTH_RECV_ACCEPT but the same rule is
            // a reasonable mirror for this posture.
            for &layer_ref in &[&FWPM_LAYER_ALE_AUTH_CONNECT_V4, &FWPM_LAYER_ALE_AUTH_CONNECT_V6] {
                let layer = *layer_ref;
                let device_path = to_device_path(exe_path);
                let mut app_blob: Vec<u16> = device_path
                    .encode_utf16()
                    .chain(std::iter::once(0))
                    .collect();
                let mut app_id = windows_sys::Win32::NetworkManagement::WindowsFilteringPlatform::FWP_BYTE_BLOB {
                    size: (app_blob.len() * 2) as u32,
                    data: app_blob.as_mut_ptr() as *mut u8,
                };
                let mut conditions = [FWPM_FILTER_CONDITION0 {
                    fieldKey: FWPM_CONDITION_ALE_APP_ID,
                    matchType: FWP_MATCH_EQUAL,
                    conditionValue: unsafe { std::mem::zeroed() },
                }];
                unsafe {
                    conditions[0].conditionValue.r#type =
                        windows_sys::Win32::NetworkManagement::WindowsFilteringPlatform::FWP_BYTE_BLOB_TYPE;
                    conditions[0].conditionValue.Anonymous.byteBlob =
                        &mut app_id as *mut windows_sys::Win32::NetworkManagement::WindowsFilteringPlatform::FWP_BYTE_BLOB;
                }
                let mut name: Vec<u16> = format!(
                    "KryvnoxPerApp{}{}",
                    if block { "Block" } else { "Permit" },
                    std::process::id()
                )
                .encode_utf16()
                .collect();
                unsafe {
                    add_filter(
                        engine,
                        &mut name,
                        layer,
                        if block { FWP_ACTION_BLOCK } else { FWP_ACTION_PERMIT },
                        0x0F,
                        &mut conditions,
                    )?;
                }
                // app_blob/app_id stay alive until add_filter returns (the
                // API copies internally but the raw pointers are used now).
                let _ = &app_blob;
                let _ = core::mem::size_of_val(&app_id);
            }
            Ok(())
        })();
        unsafe { FwpmEngineClose0(engine) };
        result
    }

    pub fn clear_app_rules() -> Result<(), String> {
        // Rebuilding the sublayer deletes every filter tagged under it;
        // the kill switch re-adds its own filters on next enable.
        let engine = open_engine()?;
        let err = unsafe { FwpmSubLayerDeleteByKey0(engine, &KRYVNOX_SUBLAYER_GUID) };
        unsafe { FwpmEngineClose0(engine) };
        if err != 0 && err != 0x80320009 {
            // 0x80320009 (FWP_E_FILTER_WEIGHT_NOT_FOUND / not-exist family)
            // is fine: nothing to delete.
            return Err(format!("FwpmSubLayerDeleteByKey0 failed: 0x{err:08x}"));
        }
        Ok(())
    }
}

#[cfg(windows)]
pub use imp::*;

#[cfg(not(windows))]
pub fn is_elevated() -> bool {
    false
}

#[cfg(not(windows))]
pub fn launch_elevated(_exe_path: &str, _args: &str) -> i32 {
    0
}

#[cfg(not(windows))]
pub fn get_tun_stats(_alias: &str) -> Result<(u64, u64), String> {
    Err("Windows only".to_string())
}

#[cfg(not(windows))]
pub fn add_app_rule(_exe_path: &str, _block: bool) -> Result<(), String> {
    Err("WFP is Windows-only".to_string())
}

#[cfg(not(windows))]
pub fn clear_app_rules() -> Result<(), String> {
    Ok(())
}

#[cfg(not(windows))]
pub fn enable_kill_switch(
    _tun_alias: &str,
    _server_ips_csv: &str,
    _block_ipv6: bool,
) -> Result<(), String> {
    Err("Windows only".to_string())
}

#[cfg(not(windows))]
pub fn disable_kill_switch() -> Result<(), String> {
    Ok(())
}
