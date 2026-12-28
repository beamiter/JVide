//! One editor, one process. Each logical session owns a pair of bounded
//! streams. Backends keep their original protocols (including minimap TSV).
//! Only the first two tabs on a line belong to the envelope.
//!
//! ```text
//!   + <TAB> id <TAB> service             open (some services greet first)
//!   service <TAB> id <TAB> payload      request or reply
//!   - <TAB> id <TAB> service             input EOF or final output EOF
//!   ? <TAB> id <TAB> status              hub observability metrics (JSON)
//! ```
//!
//! A restart gets a fresh id, so draining replies never enter a new session.

use std::{
    collections::HashMap,
    io,
    pin::Pin,
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
    task::{Context, Poll, ready},
    time::{Duration, Instant},
};
use tokio::{
    io::{
        self as aio, AsyncBufReadExt, AsyncRead, AsyncWriteExt, BufReader, BufWriter, DuplexStream,
        ReadBuf,
    },
    sync::{OwnedSemaphorePermit, Semaphore, mpsc, oneshot},
    task::JoinSet,
    time::timeout,
};
use tokio_util::io::SyncIoBridge;

// Tree-sitter accepts up to 32 MiB of source, possibly JSON-escaped as \uXXXX.
const MAX_FRAME: usize = 6 * 32 * 1024 * 1024 + 4096;
const PIPE_BYTES: usize = 64 * 1024;
const DRAIN: Duration = Duration::from_secs(3);
const SESSION_SHUTDOWN_GRACE: Duration = Duration::from_secs(8);
const LINE_SHRINK_THRESHOLD: usize = 256 * 1024;
const OUT_CHANNEL_CAPACITY: usize = 512;
const OUT_BATCH_MAX_FRAMES: usize = 64;
const OUT_BATCH_MAX_BYTES: usize = 256 * 1024;
const SERVICES: &[&str] = &[
    "simplecc",
    "simplefinder",
    "simplegit",
    "simpleline",
    "simplemarkdown",
    "simpleminimap",
    "simpleplug",
    "simpletree",
    "simpletreesitter",
];

fn service_input_budget(name: &str) -> usize {
    match name {
        "simpletreesitter" => MAX_FRAME + 128,
        "simplecc" | "simplegit" | "simplemarkdown" => 32 * 1024 * 1024 + 128,
        _ => 4 * 1024 * 1024 + 128,
    }
}

enum OutFrame {
    Data { prefix: Arc<str>, payload: Vec<u8> },
    Control(String),
}

impl OutFrame {
    fn byte_len(&self) -> usize {
        match self {
            OutFrame::Data { prefix, payload } => prefix.len() + payload.len() + 1,
            OutFrame::Control(line) => line.len(),
        }
    }
}

type Output = mpsc::Sender<OutFrame>;

async fn write_frame(writer: &mut BufWriter<aio::Stdout>, frame: OutFrame) -> io::Result<()> {
    match frame {
        OutFrame::Data { prefix, payload } => {
            writer.write_all(prefix.as_bytes()).await?;
            writer.write_all(&payload).await?;
            if !payload.ends_with(b"\n") {
                writer.write_all(b"\n").await?;
            }
        }
        OutFrame::Control(line) => {
            writer.write_all(line.as_bytes()).await?;
        }
    }
    Ok(())
}

fn spawn_stdout_writer() -> (Output, tokio::task::JoinHandle<io::Result<()>>) {
    let (tx, mut rx) = mpsc::channel::<OutFrame>(OUT_CHANNEL_CAPACITY);
    let handle = tokio::spawn(async move {
        let mut writer = BufWriter::with_capacity(64 * 1024, aio::stdout());
        while let Some(first) = rx.recv().await {
            let mut frames = 1usize;
            let mut bytes = first.byte_len();
            write_frame(&mut writer, first).await?;
            while frames < OUT_BATCH_MAX_FRAMES && bytes < OUT_BATCH_MAX_BYTES {
                match rx.try_recv() {
                    Ok(next) => {
                        frames += 1;
                        bytes += next.byte_len();
                        write_frame(&mut writer, next).await?;
                    }
                    Err(_) => break,
                }
            }
            writer.flush().await?;
        }
        writer.flush().await
    });
    (tx, handle)
}

pub fn run() -> io::Result<()> {
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(4)
        .enable_all()
        .build()?;
    // Vim signals the process group on exit. Unwind service futures so
    // process guards can also stop children in separate process groups.
    let result = runtime.block_on(async {
        #[cfg(unix)]
        {
            use tokio::signal::unix::{SignalKind, signal};
            let mut term = signal(SignalKind::terminate())?;
            tokio::select! {
                result = dispatch() => result,
                _ = term.recv() => Ok(()),
            }
        }
        #[cfg(not(unix))]
        dispatch().await
    });
    // A hung language server or blocking filesystem call cannot hold up Vim exit.
    runtime.shutdown_timeout(Duration::from_millis(500));
    result
}

async fn service(name: &str, input: Inbox, output: DuplexStream) -> io::Result<()> {
    match name {
        "simplecc" => simplecc::serve(input, output).await,
        "simplefinder" => simplefinder::serve(input, output).await,
        "simplegit" => simplegit::serve(input, output).await,
        "simpleline" => simpleline::serve(input, output).await,
        "simplemarkdown" => simplemarkdown::serve(input, output).await,
        "simpleplug" => simpleplug::serve(input, output).await,
        "simpletree" => simpletree::serve(input, output).await,
        "simpleminimap" | "simpletreesitter" => {
            let minimap = name == "simpleminimap";
            tokio::task::spawn_blocking(move || {
                let input = SyncIoBridge::new(input);
                let output = SyncIoBridge::new(output);
                if minimap {
                    simpleminimap::serve(input, output)
                } else {
                    simpletreesitter::serve(input, output)
                }
            })
            .await
            .map_err(io::Error::other)?
        }
        _ => unreachable!("only registered services may start"),
    }
}

async fn closed(out: &Output, name: &str, id: u64) -> io::Result<()> {
    out.send(OutFrame::Control(format!("-\t{id}\t{name}\n")))
        .await
        .map_err(|_| io::Error::new(io::ErrorKind::BrokenPipe, "hub stdout closed"))
}

// Removing a session closes its input and starts the cleanup deadline.
// Replacing a session is equivalent to closing the previous one.
struct Session {
    id: u64,
    started: Instant,
    budget: Arc<Semaphore>,
    sender: mpsc::UnboundedSender<Record>,
    frames_in: Arc<AtomicU64>,
    frames_out: Arc<AtomicU64>,
    _lifetime: oneshot::Sender<()>,
}

// A slow consumer must never stall stdin for the other eight services.
// Budget both the payload and the queue entry. Keep the permit until the
// complete line has been read, including its newline.
struct Record {
    bytes: Vec<u8>,
    offset: usize,
    _permit: OwnedSemaphorePermit,
}

impl Session {
    fn enqueue(&self, data: &str) -> bool {
        let cost = match u32::try_from(data.len().saturating_add(128)) {
            Ok(cost) => cost,
            Err(_) => return false,
        };
        let Ok(permit) = self.budget.clone().try_acquire_many_owned(cost) else {
            return false;
        };
        let mut bytes = Vec::with_capacity(data.len() + 1);
        bytes.extend_from_slice(data.as_bytes());
        bytes.push(b'\n');
        let ok = self
            .sender
            .send(Record {
                bytes,
                offset: 0,
                _permit: permit,
            })
            .is_ok();
        if ok {
            self.frames_in.fetch_add(1, Ordering::Relaxed);
        }
        ok
    }
}

struct Inbox {
    receiver: mpsc::UnboundedReceiver<Record>,
    current: Option<Record>,
}

impl AsyncRead for Inbox {
    fn poll_read(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        if self.current.is_none() {
            self.current = ready!(self.receiver.poll_recv(cx));
        }
        if let Some(record) = &mut self.current {
            let n = buf.remaining().min(record.bytes.len() - record.offset);
            buf.put_slice(&record.bytes[record.offset..record.offset + n]);
            record.offset += n;
            if record.offset == record.bytes.len() {
                self.current = None;
            }
        }
        Poll::Ready(Ok(()))
    }
}

async fn session(
    name: &'static str,
    id: u64,
    input: Inbox,
    end: oneshot::Receiver<()>,
    frames_out: Arc<AtomicU64>,
    out: Output,
) -> io::Result<()> {
    let (reader, output) = aio::duplex(PIPE_BYTES);
    let (deadline_tx, mut deadline_rx) = oneshot::channel::<()>();
    let task = tokio::spawn(async move {
        // EOF normally releases the backend. A blocked request (e.g. LSP
        // initialization or a wedged blocking thread) must not keep a replaced
        // session alive forever or pin a slot in `sessions`.
        let deadline = async {
            let _ = end.await;
            tokio::time::sleep(SESSION_SHUTDOWN_GRACE).await;
        };
        tokio::select! {
            result = service(name, input, output) => result,
            () = deadline => {
                let _ = deadline_tx.send(());
                Err(io::Error::new(io::ErrorKind::TimedOut, "service did not exit"))
            }
        }
    });
    let mut reader = BufReader::new(reader);
    let prefix: Arc<str> = Arc::from(format!("{name}\t{id}\t"));
    let mut line = Vec::new();
    let mut timed_out = false;
    let mut deadline_active = true;
    loop {
        tokio::select! {
            read = reader.read_until(b'\n', &mut line) => {
                if read? == 0 {
                    break;
                }
                let payload = if line.capacity() > LINE_SHRINK_THRESHOLD {
                    std::mem::take(&mut line)
                } else {
                    let copied = line.clone();
                    line.clear();
                    copied
                };
                frames_out.fetch_add(1, Ordering::Relaxed);
                if out.send(OutFrame::Data { prefix: prefix.clone(), payload }).await.is_err() {
                    task.abort();
                    return Err(io::Error::new(io::ErrorKind::BrokenPipe, "hub stdout closed"));
                }
            }
            res = &mut deadline_rx, if deadline_active => {
                match res {
                    Ok(()) => {
                        timed_out = true;
                        break;
                    }
                    Err(_) => {
                        deadline_active = false;
                    }
                }
            }
        }
    }
    if timed_out {
        task.abort();
        eprintln!("{name} session {id}: timed out during shutdown");
    } else if let Err(error) = task.await.map_err(io::Error::other).and_then(|r| r) {
        eprintln!("{name} session {id}: {error}");
    }
    closed(&out, name, id).await
}

fn parse(line: &str) -> Option<(&str, u64, &str)> {
    let (kind, rest) = line.split_once('\t')?;
    let (id, data) = rest.split_once('\t')?;
    let id = id.parse::<u64>().ok()?;
    (id > 0).then_some((kind, id, data))
}

fn format_status_json(
    started: Instant,
    active: &HashMap<&'static str, Session>,
    total_sessions: usize,
    restarts: &HashMap<&'static str, u64>,
) -> String {
    let uptime_ms = started.elapsed().as_millis();
    let active_count = active.len();
    let draining = total_sessions.saturating_sub(active_count);
    let mut entries: Vec<(&'static str, &Session)> = active.iter().map(|(&k, v)| (k, v)).collect();
    entries.sort_unstable_by_key(|(name, _)| *name);
    let mut out = format!(
        "{{\"version\":\"{}\",\"pid\":{},\"uptime_ms\":{},\"active_sessions\":{},\"draining_sessions\":{},\"services\":[",
        env!("CARGO_PKG_VERSION"),
        std::process::id(),
        uptime_ms,
        active_count,
        draining,
    );
    for (idx, (name, session)) in entries.iter().enumerate() {
        if idx > 0 {
            out.push(',');
        }
        let count = restarts.get(name).copied().unwrap_or(0).saturating_sub(1);
        out.push_str(&format!(
            "{{\"name\":\"{name}\",\"id\":{},\"uptime_ms\":{},\"frames_in\":{},\"frames_out\":{},\"restarts\":{}}}",
            session.id,
            session.started.elapsed().as_millis(),
            session.frames_in.load(Ordering::Relaxed),
            session.frames_out.load(Ordering::Relaxed),
            count,
        ));
    }
    out.push_str("]}");
    out
}

async fn dispatch() -> io::Result<()> {
    let hub_started = Instant::now();
    let mut reader = BufReader::new(aio::stdin());
    let (out, writer_handle) = spawn_stdout_writer();
    let mut active: HashMap<&'static str, Session> = HashMap::new();
    let mut starts: HashMap<&'static str, u64> = HashMap::new();
    let mut sessions = JoinSet::new();
    while let Some(frame) = jvide_io::read_request_line(&mut reader, MAX_FRAME).await? {
        while let Some(result) = sessions.try_join_next() {
            result.map_err(io::Error::other)??;
        }
        let Ok(line) = frame else {
            eprintln!("jvide-daemon: invalid or oversized frame");
            continue;
        };
        let Some((kind, id, data)) = parse(&line) else {
            eprintln!("jvide-daemon: malformed frame");
            continue;
        };
        match kind {
            "+" => {
                let Some(&name) = SERVICES.iter().find(|&&s| s == data) else {
                    eprintln!("jvide-daemon: unsupported service");
                    continue;
                };
                // Bound concurrent draining sessions even if a peer loops on restart.
                if sessions.len() >= 32 {
                    closed(&out, name, id).await?;
                    continue;
                }
                let (sender, receiver) = mpsc::unbounded_channel();
                let input = Inbox {
                    receiver,
                    current: None,
                };
                let (lifetime, end) = oneshot::channel();
                let frames_in = Arc::new(AtomicU64::new(0));
                let frames_out = Arc::new(AtomicU64::new(0));
                *starts.entry(name).or_insert(0) += 1;
                active.insert(
                    name,
                    Session {
                        id,
                        started: Instant::now(),
                        budget: Arc::new(Semaphore::new(service_input_budget(name))),
                        sender,
                        frames_in,
                        frames_out: frames_out.clone(),
                        _lifetime: lifetime,
                    },
                );
                sessions.spawn(session(name, id, input, end, frames_out, out.clone()));
            }
            "-" => {
                if active.get(data).is_some_and(|session| session.id == id) {
                    active.remove(data);
                }
            }
            "?" => {
                if data == "status" {
                    let body = format_status_json(hub_started, &active, sessions.len(), &starts);
                    let _ = out.send(OutFrame::Control(format!("?\t{id}\t{body}\n"))).await;
                }
            }
            name => {
                if let Some(session) = active.get(name)
                    && session.id == id
                    && !session.enqueue(data)
                {
                    eprintln!("{name} session {id}: input queue full or closed");
                    active.remove(name);
                }
            }
        }
    }
    drop(active);
    let drain_result = timeout(DRAIN, async {
        while let Some(result) = sessions.join_next().await {
            result.map_err(io::Error::other)??;
        }
        io::Result::Ok(())
    })
    .await
    .unwrap_or(Ok(()));
    drop(out);
    let writer_result = timeout(Duration::from_secs(1), writer_handle)
        .await
        .unwrap_or(Ok(Ok(())))
        .map_err(io::Error::other)
        .and_then(|r| r);
    drain_result.and(writer_result)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn frame_keeps_payload_tabs_and_rejects_invalid_ids() {
        assert_eq!(
            parse("simpleminimap\t23\tP\t4"),
            Some(("simpleminimap", 23, "P\t4"))
        );
        assert_eq!(parse("?\t1\tstatus"), Some(("?", 1, "status")));
        assert_eq!(parse("+\t0\tsimplecc"), None);
        assert_eq!(parse("-\t2"), None);
        assert_eq!(parse("simplegit\t-1\tgarbage"), None);
    }

    #[test]
    fn status_json_is_valid_json() {
        let active = HashMap::new();
        let starts = HashMap::new();
        let raw = format_status_json(Instant::now(), &active, 0, &starts);
        let parsed: serde_json::Value = serde_json::from_str(&raw).unwrap();
        assert_eq!(parsed["version"], env!("CARGO_PKG_VERSION"));
        assert_eq!(parsed["active_sessions"], 0);
        assert_eq!(parsed["services"].as_array().unwrap().len(), 0);
    }
}
