//! Bounded JSON-lines framing and shared IPC primitives for JVide's services.

use std::{
    io::{self, BufRead},
    process::ExitCode,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
};
use tokio::io::{AsyncBufRead, AsyncBufReadExt, AsyncWrite, AsyncWriteExt, BufWriter};
use tokio::sync::{Notify, mpsc};
use tokio::task::JoinHandle;
use tokio::time::{Instant, timeout, timeout_at};

/// Complete set of Git environment overrides that must be cleared before
/// running `-C <dir>` git subprocesses so an outer `git commit`/`rebase` or
/// inherited pathspec setting never redirects or corrupts repository operations.
pub const GIT_REPOSITORY_ENV_VARS: [&str; 12] = [
    "GIT_DIR",
    "GIT_WORK_TREE",
    "GIT_INDEX_FILE",
    "GIT_OBJECT_DIRECTORY",
    "GIT_ALTERNATE_OBJECT_DIRECTORIES",
    "GIT_COMMON_DIR",
    "GIT_CEILING_DIRECTORIES",
    "GIT_DISCOVERY_ACROSS_FILESYSTEM",
    "GIT_LITERAL_PATHSPECS",
    "GIT_GLOB_PATHSPECS",
    "GIT_NOGLOB_PATHSPECS",
    "GIT_ICASE_PATHSPECS",
];

/// Default deadline for one producer to enqueue a reply before the stdout path
/// is considered stalled.
pub const DEFAULT_EVENT_SEND_TIMEOUT: Duration = Duration::from_secs(2);

const WRITER_BATCH_MAX_LINES: usize = 64;
const WRITER_BATCH_MAX_BYTES: usize = 256 * 1024;

/// Standalone subcommands own their runtime. The multiplexed daemon calls
/// `serve` directly, so one service never starts or shuts down another's pool.
pub fn run_cli(main: impl Future<Output = ExitCode>) -> ExitCode {
    let runtime = match tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
    {
        Ok(runtime) => runtime,
        Err(error) => {
            eprintln!("jvide-daemon: could not start runtime: {error}");
            return ExitCode::FAILURE;
        }
    };
    let exit = runtime.block_on(main);
    // A blocked stdio or filesystem call can outlive its async owner.
    runtime.shutdown_timeout(Duration::from_secs(1));
    exit
}

fn finish_request_line(mut bytes: Vec<u8>, too_long: bool, limit: usize) -> Result<String, String> {
    if bytes.last() == Some(&b'\r') {
        bytes.pop();
    }
    if too_long || bytes.len() > limit {
        return Err(format!("request line exceeds {limit} bytes"));
    }
    String::from_utf8(bytes).map_err(|_| "request line is not valid UTF-8".to_string())
}

/// Read one bounded JSONL record and discard the remainder of an oversized
/// record through its newline. The next valid request can then still be
/// processed; `AsyncBufReadExt::lines()` cannot provide either guarantee.
pub async fn read_request_line<R>(
    reader: &mut R,
    limit: usize,
) -> std::io::Result<Option<Result<String, String>>>
where
    R: AsyncBufRead + Unpin,
{
    let mut bytes = Vec::new();
    let mut too_long = false;

    loop {
        let available = reader.fill_buf().await?;
        if available.is_empty() {
            return if bytes.is_empty() && !too_long {
                Ok(None)
            } else {
                Ok(Some(finish_request_line(bytes, too_long, limit)))
            };
        }

        let newline = available.iter().position(|byte| *byte == b'\n');
        let content_len = newline.unwrap_or(available.len());
        let consumed = newline.map_or(available.len(), |position| position + 1);
        if !too_long {
            // CR in CRLF is framing, so retain one extra byte until the record
            // is finished and strip it before enforcing the documented limit.
            if bytes.len().saturating_add(content_len) > limit.saturating_add(1) {
                bytes.clear();
                too_long = true;
            } else {
                bytes.extend_from_slice(&available[..content_len]);
            }
        }
        reader.consume(consumed);

        if newline.is_some() {
            return Ok(Some(finish_request_line(bytes, too_long, limit)));
        }
    }
}

/// Synchronous counterpart of [`read_request_line`] for blocking services.
pub fn read_request_line_sync<R: BufRead>(
    reader: &mut R,
    limit: usize,
) -> io::Result<Option<Result<String, String>>> {
    let mut bytes = Vec::new();
    let mut too_long = false;

    loop {
        let available = reader.fill_buf()?;
        if available.is_empty() {
            return if bytes.is_empty() && !too_long {
                Ok(None)
            } else {
                Ok(Some(finish_request_line(bytes, too_long, limit)))
            };
        }

        let newline = available.iter().position(|byte| *byte == b'\n');
        let content_len = newline.unwrap_or(available.len());
        let consumed = newline.map_or(available.len(), |position| position + 1);
        if !too_long {
            if bytes.len().saturating_add(content_len) > limit.saturating_add(1) {
                bytes.clear();
                too_long = true;
            } else {
                bytes.extend_from_slice(&available[..content_len]);
            }
        }
        reader.consume(consumed);

        if newline.is_some() {
            return Ok(Some(finish_request_line(bytes, too_long, limit)));
        }
    }
}

/// Returned when the bounded event writer has closed or timed out under
/// backpressure.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct EventSendError;

impl std::fmt::Display for EventSendError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("event output stream closed or stalled")
    }
}

impl std::error::Error for EventSendError {}

/// Shared, fail-closed sender for bounded JSONL replies.
///
/// Every producer shares the same stall bit and notification primitive so a
/// stalled downstream reader wakes request loops parked on stdin immediately
/// rather than deadlocking the service.
#[derive(Clone)]
pub struct EventTx {
    sender: mpsc::Sender<String>,
    stalled: Arc<AtomicBool>,
    stalled_notify: Arc<Notify>,
    send_timeout: Duration,
}

impl EventTx {
    pub fn new(sender: mpsc::Sender<String>) -> Self {
        Self::with_timeout(sender, DEFAULT_EVENT_SEND_TIMEOUT)
    }

    pub fn with_timeout(sender: mpsc::Sender<String>, send_timeout: Duration) -> Self {
        Self {
            sender,
            stalled: Arc::new(AtomicBool::new(false)),
            stalled_notify: Arc::new(Notify::new()),
            send_timeout,
        }
    }

    pub fn is_stalled(&self) -> bool {
        self.stalled.load(Ordering::Acquire)
    }

    pub fn is_closed(&self) -> bool {
        self.is_stalled() || self.sender.is_closed()
    }

    pub fn mark_stalled(&self) {
        if !self.stalled.swap(true, Ordering::AcqRel) {
            self.stalled_notify.notify_waiters();
        }
    }

    pub async fn wait_stalled(&self) {
        loop {
            let notified = self.stalled_notify.notified();
            if self.is_stalled() {
                return;
            }
            notified.await;
        }
    }

    pub async fn send(&self, line: String) -> Result<(), EventSendError> {
        if self.is_stalled() {
            return Err(EventSendError);
        }
        match timeout(self.send_timeout, self.sender.send(line)).await {
            Ok(Ok(())) => Ok(()),
            Ok(Err(_)) | Err(_) => {
                self.mark_stalled();
                Err(EventSendError)
            }
        }
    }

    pub fn try_send(&self, line: String) -> Result<(), mpsc::error::TrySendError<String>> {
        if self.is_stalled() {
            return Err(mpsc::error::TrySendError::Closed(line));
        }
        match self.sender.try_send(line) {
            Ok(()) => Ok(()),
            Err(mpsc::error::TrySendError::Closed(line)) => {
                self.mark_stalled();
                Err(mpsc::error::TrySendError::Closed(line))
            }
            Err(full) => Err(full),
        }
    }

    pub async fn reserve(&self) -> Result<mpsc::Permit<'_, String>, EventSendError> {
        if self.is_stalled() {
            return Err(EventSendError);
        }
        match timeout(self.send_timeout, self.sender.reserve()).await {
            Ok(Ok(permit)) => Ok(permit),
            Ok(Err(_)) | Err(_) => {
                self.mark_stalled();
                Err(EventSendError)
            }
        }
    }
}

/// Keep the output task tied to its service. When a logical channel closes or
/// its handler is cancelled, a stalled writer must never retain the pipe.
///
/// Queued frames are coalesced through a `BufWriter` before each `flush()` so
/// bursty replies (e.g., tree scans, minimap strips, diagnostic batches) avoid
/// paying one write syscall per line.
pub struct EventWriter(JoinHandle<io::Result<()>>);

impl EventWriter {
    pub fn start(
        out: impl AsyncWrite + Unpin + Send + 'static,
        mut rx: mpsc::Receiver<String>,
    ) -> Self {
        Self(tokio::spawn(async move {
            let mut out = BufWriter::with_capacity(64 * 1024, out);
            while let Some(line) = rx.recv().await {
                let mut lines = 1usize;
                let mut bytes = line.len() + 1;
                out.write_all(line.as_bytes()).await?;
                out.write_all(b"\n").await?;
                while lines < WRITER_BATCH_MAX_LINES && bytes < WRITER_BATCH_MAX_BYTES {
                    match rx.try_recv() {
                        Ok(next) => {
                            lines += 1;
                            bytes += next.len() + 1;
                            out.write_all(next.as_bytes()).await?;
                            out.write_all(b"\n").await?;
                        }
                        Err(_) => break,
                    }
                }
                out.flush().await?;
            }
            out.flush().await
        }))
    }

    /// Drain queued replies once all event producers have released their senders.
    pub async fn finish(self) -> io::Result<()> {
        self.finish_by(Instant::now() + Duration::from_secs(2))
            .await
    }

    pub async fn finish_by(mut self, deadline: Instant) -> io::Result<()> {
        // An unresponsive reader is a normal session disconnect. Abandon
        // outstanding replies at the deadline without failing the CLI process.
        match timeout_at(deadline, &mut self.0).await {
            Ok(result) => result.map_err(io::Error::other)?,
            Err(_) => Ok(()),
        }
    }
}

impl Drop for EventWriter {
    fn drop(&mut self) {
        self.0.abort();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    #[test]
    fn sync_reader_skips_oversized_line_and_reads_next() {
        let mut cursor = Cursor::new(b"abcdef\r\nok\n".as_slice());
        assert!(read_request_line_sync(&mut cursor, 4).unwrap().unwrap().is_err());
        assert_eq!(
            read_request_line_sync(&mut cursor, 4).unwrap().unwrap().unwrap(),
            "ok"
        );
        assert!(read_request_line_sync(&mut cursor, 4).unwrap().is_none());
    }

    fn block_on<F: Future>(future: F) -> F::Output {
        tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap()
            .block_on(future)
    }

    #[test]
    fn event_tx_wakes_waiters_when_stalled() {
        block_on(async {
            let (tx, _rx) = mpsc::channel(1);
            let events = EventTx::with_timeout(tx, Duration::from_millis(20));
            events.send("first".into()).await.unwrap();
            let waiter = {
                let events = events.clone();
                tokio::spawn(async move { events.wait_stalled().await })
            };
            assert!(events.send("second".into()).await.is_err());
            assert!(events.is_stalled());
            timeout(Duration::from_secs(1), waiter)
                .await
                .expect("wait_stalled did not wake")
                .unwrap();
        });
    }

    #[test]
    fn event_writer_coalesces_burst_and_flushes_all() {
        block_on(async {
            let (tx, rx) = mpsc::channel(16);
            let (mut client, server) = tokio::io::duplex(4096);
            let writer = EventWriter::start(server, rx);
            for i in 0..8 {
                tx.send(format!("line-{i}")).await.unwrap();
            }
            drop(tx);
            writer.finish().await.unwrap();
            let mut got = String::new();
            tokio::io::AsyncReadExt::read_to_string(&mut client, &mut got)
                .await
                .unwrap();
            assert_eq!(got.lines().count(), 8);
            assert_eq!(got.lines().last(), Some("line-7"));
        });
    }
}
