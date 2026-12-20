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
        FWP_UINT16, FWP_UINT64, FWP_UINT8, FWP_V4_ADDR_AND_MASK, FWP_V4_ADDR_MASK,
        FWP_V6_ADDR_AND_MASK, FWP_V6_ADDR_MASK,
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

    // Dedicated sublayer for per-app WFP rules so clearing them never
    // removes the kill-switch sublayer (and vice versa).
    // {B2F4A81C-3D19-4C77-8A25-5E91C4D80F02}
    const KRYVNOX_APP_SUBLAYER_GUID: GUID = GUID {
        data1: 0xb2f4a81c,
        data2: 0x3d19,
        data3: 0x4c77,
        data4: [0x8a, 0x25, 0x5e, 0x91, 0xc4, 0xd8, 0x0f, 0x02],
    };

    const RPC_C_AUTHN_WINNT: u32 = 10;

    // FWP_DATA_TYPE values for addr-mask conditions. windows-sys names them
    // FWP_V4_ADDR_MASK / FWP_V6_ADDR_MASK (= 256 / 257 per fwptypes.h).
    // Do NOT guess small sequential values: 14 is
    // FWP_SECURITY_DESCRIPTOR_TYPE and 15 is FWP_TOKEN_INFORMATION_TYPE,
    // which make BFE reinterpret the addr-mask struct and crash/error.
    const FWP_V4_ADDR_MASK_TYPE: FWP_DATA_TYPE = FWP_V4_ADDR_MASK;
    const FWP_V6_ADDR_MASK_TYPE: FWP_DATA_TYPE = FWP_V6_ADDR_MASK;

    struct WfpState {
        engine: HANDLE,
    }

    unsafe impl Send for WfpState {}

    static WFP_STATE: Lazy<Mutex<Option<WfpState>>> = Lazy::new(|| Mutex::new(None));
    static APP_WFP_STATE: Lazy<Mutex<Option<WfpState>>> = Lazy::new(|| Mutex::new(None));

    fn to_wide(s: &str) -> Vec<u16> {
        OsStr::new(s).encode_wide().chain(std::iter::once(0)).collect()
    }

    fn dbg(msg: &str) {
        if std::env::var_os("KRYVNOX_WFP_DEBUG").is_none() {
            return;
        }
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
        // FWP_V4_ADDR_AND_MASK fields are in network byte order: a /8 mask
        // must read 0xFF000000. from_le_bytes byte-swaps it into
        // 0x000000FF, and non-/8 masks like 255.240.0.0 become
        // non-contiguous (0x0000F0FF) -> FWP_E_INVALID_NET_MASK 0x8032001F,
        // which aborted the whole kill-switch setup.
        let mut addr_mask = FWP_V4_ADDR_AND_MASK {
            addr: u32::from_be_bytes(ip.octets()),
            mask: u32::from_be_bytes(mask.octets()),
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
        add_filter_in_sublayer(
            engine,
            name,
            KRYVNOX_SUBLAYER_GUID,
            layer,
            action,
            weight_val,
            conditions,
        )
    }

    unsafe fn add_filter_in_sublayer(
        engine: HANDLE,
        name: &mut Vec<u16>,
        sublayer_key: GUID,
        layer: GUID,
        action: u32,
        weight_val: u8,
        conditions: &mut [FWPM_FILTER_CONDITION0],
    ) -> Result<(), String> {
        let mut filter: FWPM_FILTER0 = std::mem::zeroed();
        filter.displayData.name = name.as_mut_ptr();
        filter.layerKey = layer;
        filter.subLayerKey = sublayer_key;
        filter.action.r#type = action;
        filter.weight.r#type = FWP_UINT8;
        filter.weight.Anonymous.uint8 = weight_val;
        if !conditions.is_empty() {
            filter.numFilterConditions = conditions.len() as u32;
            filter.filterCondition = conditions.as_mut_ptr();
        }
        let mut filter_id = 0u64;
        dbg(&format!(
            "filter add BEFORE layer1={:08x} act={action} w={weight_val} n={}",
            layer.data1,
            conditions.len()
        ));
        let err = FwpmFilterAdd0(engine, &filter, null_mut(), &mut filter_id);
        dbg(&format!("filter add AFTER err=0x{err:08x} id={filter_id}"));
        if err != 0 {
            return Err(format!("FwpmFilterAdd0 failed: 0x{err:08x}"));
        }
        let _ = FWP_BYTE_ARRAY16 { byteArray16: [0; 16] };
        Ok(())
    }

    // ---- Per-app WFP rules -------------------------------------------
    //
    // Hold a dedicated dynamic WFP session (APP_WFP_STATE) and sublayer
    // (KRYVNOX_APP_SUBLAYER_GUID) for the lifetime of the process. Dynamic
    // filters are removed by Windows BFE as soon as their session closes, so
    // keeping this handle open makes rules actually persist until
    // clear_app_rules() or daemon exit (and still guarantees automatic
    // cleanup on crash).

    fn ensure_app_engine() -> Result<HANDLE, String> {
        let mut guard = APP_WFP_STATE
            .lock()
            .map_err(|_| "app wfp lock poisoned".to_string())?;
        if let Some(state) = guard.as_ref() {
            return Ok(state.engine);
        }
        let mut session: FWPM_SESSION0 = unsafe { std::mem::zeroed() };
        let session_name = to_wide("Kryvnox Per-App WFP Rules");
        session.displayData.name = session_name.as_ptr() as *mut u16;
        session.flags = FWPM_SESSION_FLAG_DYNAMIC;
        let mut engine: HANDLE = std::ptr::null_mut();
        let err = unsafe {
            FwpmEngineOpen0(null(), RPC_C_AUTHN_WINNT, null(), &session, &mut engine)
        };
        if err != 0 || engine.is_null() {
            return Err(format!(
                "FwpmEngineOpen0 failed: 0x{err:08x} (requires Administrator)"
            ));
        }

        let sublayer_name = to_wide("Kryvnox Per-App Sublayer");
        let mut sublayer: FWPM_SUBLAYER0 = unsafe { std::mem::zeroed() };
        sublayer.subLayerKey = KRYVNOX_APP_SUBLAYER_GUID;
        sublayer.displayData.name = sublayer_name.as_ptr() as *mut u16;
        sublayer.weight = 0xFFFE;
        let sub_err = unsafe { FwpmSubLayerAdd0(engine, &sublayer, null_mut()) };
        if sub_err != 0 {
            unsafe { FwpmEngineClose0(engine) };
            return Err(format!("FwpmSubLayerAdd0 (app) failed: 0x{sub_err:08x}"));
        }

        *guard = Some(WfpState { engine });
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
        let engine = ensure_app_engine()?;
        // ALE_AUTH_CONNECT on both v4 and v6 catches outbound TCP/UDP;
        // filters remain active in APP_WFP_STATE until clear_app_rules()
        // or process exit.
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
            conditions[0].conditionValue.r#type =
                windows_sys::Win32::NetworkManagement::WindowsFilteringPlatform::FWP_BYTE_BLOB_TYPE;
            conditions[0].conditionValue.Anonymous.byteBlob =
                &mut app_id as *mut windows_sys::Win32::NetworkManagement::WindowsFilteringPlatform::FWP_BYTE_BLOB;
            let mut name: Vec<u16> = format!(
                "KryvnoxPerApp{}{}",
                if block { "Block" } else { "Permit" },
                std::process::id()
            )
            .encode_utf16()
            .chain(std::iter::once(0))
            .collect();
            unsafe {
                add_filter_in_sublayer(
                    engine,
                    &mut name,
                    KRYVNOX_APP_SUBLAYER_GUID,
                    layer,
                    if block { FWP_ACTION_BLOCK } else { FWP_ACTION_PERMIT },
                    0x0F,
                    &mut conditions,
                )?;
            }
            let _ = &app_blob;
            let _ = core::mem::size_of_val(&app_id);
        }
        Ok(())
    }

    pub fn clear_app_rules() -> Result<(), String> {
        let mut guard = APP_WFP_STATE
            .lock()
            .map_err(|_| "app wfp lock poisoned".to_string())?;
        if let Some(state) = guard.take() {
            let err = unsafe { FwpmSubLayerDeleteByKey0(state.engine, &KRYVNOX_APP_SUBLAYER_GUID) };
            unsafe { FwpmEngineClose0(state.engine) };
            if err != 0 && err != 0x80320009 {
                return Err(format!("FwpmSubLayerDeleteByKey0 failed: 0x{err:08x}"));
            }
        }
        Ok(())
    }

    // ---- Windows DPAPI master-key wrapping ----------------------------

    fn hex_encode(bytes: &[u8]) -> String {
        const HEX: &[u8; 16] = b"0123456789abcdef";
        let mut out = String::with_capacity(bytes.len() * 2);
        for &b in bytes {
            out.push(HEX[(b >> 4) as usize] as char);
            out.push(HEX[(b & 0x0f) as usize] as char);
        }
        out
    }

    fn hex_decode(s: &str) -> Result<Vec<u8>, String> {
        let s = s.trim();
        if s.len() % 2 != 0 {
            return Err("odd hex length".to_string());
        }
        let mut out = Vec::with_capacity(s.len() / 2);
        for chunk in s.as_bytes().chunks_exact(2) {
            let hi = (chunk[0] as char)
                .to_digit(16)
                .ok_or_else(|| "invalid hex char".to_string())?;
            let lo = (chunk[1] as char)
                .to_digit(16)
                .ok_or_else(|| "invalid hex char".to_string())?;
            out.push(((hi << 4) | lo) as u8);
        }
        Ok(out)
    }

    pub fn dpapi_protect_hex(plain_hex: &str) -> Result<String, String> {
        use windows_sys::Win32::Foundation::LocalFree;
        use windows_sys::Win32::Security::Cryptography::{
            CryptProtectData, CRYPT_INTEGER_BLOB, CRYPTPROTECT_UI_FORBIDDEN,
        };
        let mut plain = hex_decode(plain_hex)?;
        let input = CRYPT_INTEGER_BLOB {
            cbData: plain.len() as u32,
            pbData: plain.as_mut_ptr(),
        };
        let mut output = CRYPT_INTEGER_BLOB {
            cbData: 0,
            pbData: null_mut(),
        };
        let desc = to_wide("Kryvnox VPN Master Key");
        let ok = unsafe {
            CryptProtectData(
                &input,
                desc.as_ptr(),
                null(),
                null_mut(),
                null(),
                CRYPTPROTECT_UI_FORBIDDEN,
                &mut output,
            )
        };
        for b in &mut plain {
            *b = 0;
        }
        if ok == 0 || output.pbData.is_null() {
            return Err("CryptProtectData failed".to_string());
        }
        let slice = unsafe { std::slice::from_raw_parts(output.pbData, output.cbData as usize) };
        let encoded = hex_encode(slice);
        unsafe { LocalFree(output.pbData as _) };
        Ok(encoded)
    }

    pub fn dpapi_unprotect_hex(blob_hex: &str) -> Result<String, String> {
        use windows_sys::Win32::Foundation::LocalFree;
        use windows_sys::Win32::Security::Cryptography::{
            CryptUnprotectData, CRYPT_INTEGER_BLOB, CRYPTPROTECT_UI_FORBIDDEN,
        };
        let mut blob = hex_decode(blob_hex)?;
        let input = CRYPT_INTEGER_BLOB {
            cbData: blob.len() as u32,
            pbData: blob.as_mut_ptr(),
        };
        let mut output = CRYPT_INTEGER_BLOB {
            cbData: 0,
            pbData: null_mut(),
        };
        let ok = unsafe {
            CryptUnprotectData(
                &input,
                null_mut(),
                null(),
                null_mut(),
                null(),
                CRYPTPROTECT_UI_FORBIDDEN,
                &mut output,
            )
        };
        if ok == 0 || output.pbData.is_null() {
            return Err("CryptUnprotectData failed".to_string());
        }
        let slice =
            unsafe { std::slice::from_raw_parts_mut(output.pbData, output.cbData as usize) };
        let encoded = hex_encode(slice);
        for b in slice.iter_mut() {
            *b = 0;
        }
        unsafe { LocalFree(output.pbData as _) };
        Ok(encoded)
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

#[cfg(not(windows))]
pub fn dpapi_protect_hex(_plain_hex: &str) -> Result<String, String> {
    Err("DPAPI is Windows-only".to_string())
}

#[cfg(not(windows))]
pub fn dpapi_unprotect_hex(_blob_hex: &str) -> Result<String, String> {
    Err("DPAPI is Windows-only".to_string())
}

#[cfg(all(test, windows))]
mod tests {
    use super::*;

    #[test]
    fn dpapi_round_trip() {
        let secret_hex = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff";
        let wrapped = dpapi_protect_hex(secret_hex).expect("dpapi protect");
        assert_ne!(wrapped, secret_hex);
        let unwrapped = dpapi_unprotect_hex(&wrapped).expect("dpapi unprotect");
        assert_eq!(unwrapped, secret_hex);
    }
}
