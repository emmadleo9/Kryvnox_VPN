use once_cell::sync::Lazy;
use serde::{Deserialize, Serialize};
use std::sync::Arc;
use std::time::{Duration, Instant};
use tokio::net::TcpStream;
use tokio::runtime::Runtime;
use tokio::sync::Semaphore;

static RUNTIME: Lazy<Runtime> = Lazy::new(|| {
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(4)
        .enable_all()
        .build()
        .expect("tokio runtime")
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
