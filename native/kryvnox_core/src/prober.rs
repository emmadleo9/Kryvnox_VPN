use once_cell::sync::Lazy;
use serde::{Deserialize, Serialize};
use std::sync::Arc;
use std::time::{Duration, Instant};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;
use tokio::runtime::Runtime;
use tokio::sync::Semaphore;
use tokio_rustls::rustls::{ClientConfig, RootCertStore};
use tokio_rustls::TlsConnector;

static RUNTIME: Lazy<Runtime> = Lazy::new(|| {
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(4)
        .enable_all()
        .build()
        .expect("tokio runtime")
});

static TLS_CLIENT_CONFIG: Lazy<Arc<ClientConfig>> = Lazy::new(|| {
    let mut roots = RootCertStore::empty();
    roots.extend(webpki_roots::TLS_SERVER_ROOTS.iter().cloned());
    Arc::new(
        ClientConfig::builder()
            .with_root_certificates(roots)
            .with_no_client_auth(),
    )
});

#[derive(Deserialize)]
pub struct ProbeTarget {
    pub id: String,
    pub host: String,
    pub port: u16,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ProbeResult {
    pub id: String,
    pub ping_ms: i64,
}

#[derive(Deserialize)]
pub struct SpeedTarget {
    pub id: String,
    pub host: String,
    pub port: u16,
    /// Path requested over TLS (must return a large body).
    #[serde(default = "default_speed_path")]
    pub path: String,
    /// Whole-download budget in ms.
    #[serde(default = "default_speed_timeout")]
    pub timeout_ms: u64,
}
fn default_speed_path() -> String { "/speedtest/10MB".to_string() }
fn default_speed_timeout() -> u64 { 8000 }

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SpeedResult {
    pub id: String,
    /// Measured goodput in Mbit/s; -1 when unreachable or TLS unsupported.
    pub speed_mbps: f64,
}

/// Minimal TLS client for the speed probe: uses a shared rustls ClientConfig
/// (webpki roots) to fetch one large object over HTTP/1.1 and measures goodput.
/// Counts bytes without buffering the body in RAM and enforces [timeout] as a
/// whole-download deadline.
async fn tls_fetch_goodput(
    host: &str,
    port: u16,
    path: &str,
    timeout: Duration,
) -> Result<(usize, Duration), String> {
    let connector = TlsConnector::from(Arc::clone(&TLS_CLIENT_CONFIG));
    let started = Instant::now();
    let deadline = tokio::time::Instant::now() + timeout;

    let server_name = rustls_pki_types::ServerName::try_from(host.to_string())
        .map_err(|e| format!("bad host: {e}"))?;

    let tcp = tokio::time::timeout_at(deadline, TcpStream::connect((host, port)))
        .await
        .map_err(|_| "connect timeout".to_string())?
        .map_err(|e| format!("connect: {e}"))?;

    let mut stream = tokio::time::timeout_at(deadline, connector.connect(server_name, tcp))
        .await
        .map_err(|_| "tls timeout".to_string())?
        .map_err(|e| format!("tls: {e}"))?;

    let request = format!(
        "GET {path} HTTP/1.1\r\nHost: {host}\r\nConnection: close\r\nUser-Agent: kryvnox-probe\r\n\r\n"
    );
    tokio::time::timeout_at(deadline, stream.write_all(request.as_bytes()))
        .await
        .map_err(|_| "write timeout".to_string())?
        .map_err(|e| format!("write: {e}"))?;

    // Stream into a fixed 64 KB stack buffer and only accumulate byte count.
    let mut total_bytes: usize = 0;
    let mut chunk = [0u8; 65_536];
    const MAX_BYTES: usize = 1 << 26; // 64 MB safety cap
    loop {
        let n = match tokio::time::timeout_at(deadline, stream.read(&mut chunk)).await {
            Ok(Ok(n)) => n,
            Ok(Err(e)) => return Err(format!("read: {e}")),
            Err(_) => {
                // If we already downloaded meaningful data before the budget
                // elapsed, report goodput measured so far.
                if total_bytes > 0 {
                    break;
                }
                return Err("read timeout".to_string());
            }
        };
        if n == 0 {
            break;
        }
        total_bytes += n;
        if total_bytes >= MAX_BYTES {
            break;
        }
    }
    let elapsed = started.elapsed();
    Ok((total_bytes, elapsed))
}

/// Concurrent TLS throughput probe. Returns SpeedResults as JSON.
pub fn probe_speed(targets_json: &str) -> Result<String, String> {
    let targets: Vec<SpeedTarget> =
        serde_json::from_str(targets_json).map_err(|e| format!("invalid speed json: {e}"))?;
    let results = RUNTIME.block_on(async move {
        let mut handles = Vec::with_capacity(targets.len());
        for target in targets {
            handles.push(tokio::spawn(async move {
                let speed = if target.host.is_empty() || target.port == 0 {
                    -1.0
                } else {
                    let timeout = Duration::from_millis(target.timeout_ms.clamp(1000, 30_000));
                    match tls_fetch_goodput(&target.host, target.port, &target.path, timeout).await {
                        Ok((bytes, elapsed)) if elapsed.as_secs_f64() > 0.05 => {
                            (bytes as f64 * 8.0) / elapsed.as_secs_f64() / 1_000_000.0
                        }
                        _ => -1.0,
                    }
                };
                SpeedResult { id: target.id, speed_mbps: speed }
            }));
        }
        let mut out = Vec::with_capacity(handles.len());
        for handle in handles {
            if let Ok(item) = handle.await {
                out.push(item);
            }
        }
        out
    });
    serde_json::to_string(&results).map_err(|e| format!("serialize speed results: {e}"))
}

pub fn probe_endpoints(targets_json: &str, timeout_ms: u64, concurrency: usize) -> Result<String, String> {
    let targets: Vec<ProbeTarget> =
        serde_json::from_str(targets_json).map_err(|e| format!("invalid probe json: {e}"))?;

    let timeout = Duration::from_millis(timeout_ms.clamp(200, 10_000));
    let sem = Arc::new(Semaphore::new(concurrency.clamp(1, 256)));

    let results = RUNTIME.block_on(async move {
        let mut handles = Vec::with_capacity(targets.len());
        for target in targets {
            let permit_pool = Arc::clone(&sem);
            handles.push(tokio::spawn(async move {
                let Ok(_permit) = permit_pool.acquire_owned().await else {
                    return ProbeResult {
                        id: target.id,
                        ping_ms: -1,
                    };
                };
                if target.host.is_empty() || target.port == 0 {
                    return ProbeResult {
                        id: target.id,
                        ping_ms: -1,
                    };
                }
                let addr = format!("{}:{}", target.host, target.port);
                let started = Instant::now();
                let ping_ms = match tokio::time::timeout(timeout, TcpStream::connect(&addr)).await {
                    Ok(Ok(stream)) => {
                        drop(stream);
                        started.elapsed().as_millis().max(1) as i64
                    }
                    _ => -1,
                };
                ProbeResult {
                    id: target.id,
                    ping_ms,
                }
            }));
        }

        let mut out = Vec::with_capacity(handles.len());
        for handle in handles {
            if let Ok(item) = handle.await {
                out.push(item);
            }
        }
        out
    });

    serde_json::to_string(&results).map_err(|e| format!("serialize probe results: {e}"))
}
