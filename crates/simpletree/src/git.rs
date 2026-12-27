use anyhow::{Context, Result, bail};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use tokio::io::{self, AsyncBufRead, AsyncBufReadExt, AsyncRead, AsyncReadExt, BufReader};
use tokio::process::Child;
use tokio_util::sync::CancellationToken;

const CACHE_TTL: Duration = Duration::from_secs(5);
/// Upper bound on one `git status` run.  Without it a repository on a stalled
/// NFS/sshfs mount, or one with a contended index lock, holds its request slot
/// for as long as the mount takes to give up — which can be never.  simplegit
/// uses 15 s and simpleline 5 s; the longer of the two is the right one here
/// because `--untracked-files=all` walks every untracked directory as well,
/// which is strictly more work than the `normal` status simpleline runs.
const GIT_TIMEOUT: Duration = Duration::from_secs(15);
/// Repos with more dirty paths than this get truncated with a warning so a
/// single pathological worktree cannot flood the protocol stream.
pub const MAX_STATUS_ENTRIES: usize = 20_000;
/// Read one NUL-terminated field at a time. Allow room for long paths and
/// porcelain headers while bounding even a malformed, unterminated record.
const MAX_STATUS_FIELD_BYTES: usize = 64 * 1024;
const MAX_GIT_STDERR_BYTES: usize = 8 * 1024;
/// Git exports the repository it is working on into the environment of the
/// editor it launches: `git commit`, `git rebase -i` and `git merge` all set
/// GIT_DIR and GIT_INDEX_FILE, and GIT_DIR takes precedence over the discovery
/// that `-C` drives.  A tree opened on repository B from inside the Vim that
/// `git commit` started in repository A would otherwise be painted with A's
/// marks — and, because status refreshes the index it is handed, the polling
/// would write into the live index of a commit in progress. As in simplegit
/// and simpleline, drop the repository overrides before spawning git.
const GIT_REPOSITORY_ENV_VARS: [&str; 12] = [
    "GIT_DIR",
    "GIT_WORK_TREE",
    "GIT_INDEX_FILE",
    "GIT_OBJECT_DIRECTORY",
    "GIT_ALTERNATE_OBJECT_DIRECTORIES",
    "GIT_COMMON_DIR",
    "GIT_CEILING_DIRECTORIES",
    "GIT_DISCOVERY_ACROSS_FILESYSTEM",
    // These overrides can conflict with --literal-pathspecs.
    "GIT_LITERAL_PATHSPECS",
    "GIT_GLOB_PATHSPECS",
    "GIT_NOGLOB_PATHSPECS",
    "GIT_ICASE_PATHSPECS",
];
/// How far below a non-repository root to look for repositories.  `~/projects`
/// needs 1 and `~/work/<client>/<repo>` needs 2; past that the walk costs more
/// than the marks are worth, and a tree rooted that far above its code has
/// bigger problems.
const MAX_REPO_SCAN_DEPTH: usize = 3;
/// Upper bound on repositories covered by one request, so a directory of
/// hundreds of checkouts cannot turn one keystroke into hundreds of processes.
const MAX_REPOS: usize = 32;

/// Per-file and aggregated per-directory status codes, keyed by absolute path.
/// Codes: C conflict, M worktree-modified, S staged, U untracked, D deleted.
/// A file can carry two codes ("SM"); consumers render the first.
pub type StatusMap = HashMap<String, String>;

#[derive(Clone)]
struct CachedStatus {
    statuses: Arc<StatusMap>,
    truncated: bool,
    taken_at: Instant,
}

/// A prefixed status is not the repository's full status, so the prefix has to
/// be part of the key or a scoped run would answer an unscoped request.
type CacheKey = (PathBuf, Option<String>);

#[derive(Default)]
struct CachedRepos {
    epoch: u64,
    map: HashMap<CacheKey, CachedStatus>,
}

#[derive(Clone, Default)]
pub struct GitCache {
    repos: Arc<Mutex<CachedRepos>>,
}

impl GitCache {
    /// Also invalidate in-flight status runs. A slow result arriving after a
    /// watch event must not populate the next refresh with pre-change data.
    pub fn mark_all_dirty(&self) {
        if let Ok(mut repos) = self.repos.lock() {
            repos.epoch = repos.epoch.wrapping_add(1);
            repos.map.clear();
        }
    }

    fn lookup(&self, key: &CacheKey, force: bool) -> (u64, Option<CachedStatus>) {
        let Ok(repos) = self.repos.lock() else {
            return (0, None);
        };
        let hit = repos
            .map
            .get(key)
            .filter(|cached| !force && cached.taken_at.elapsed() <= CACHE_TTL)
            .cloned();
        (repos.epoch, hit)
    }

    fn store(&self, key: CacheKey, statuses: Arc<StatusMap>, truncated: bool, epoch: u64) {
        let Ok(mut repos) = self.repos.lock() else {
            return;
        };
        if repos.epoch != epoch {
            return;
        }
        // Changing roots can generate arbitrarily many prefix keys even
        // without filesystem events. Keep at most one full discovery batch.
        if repos.map.len() >= MAX_REPOS
            && !repos.map.contains_key(&key)
            && let Some(oldest) = repos
                .map
                .iter()
                .min_by_key(|(_, cached)| cached.taken_at)
                .map(|(key, _)| key.clone())
        {
            repos.map.remove(&oldest);
        }
        repos.map.insert(
            key,
            CachedStatus {
                statuses,
                truncated,
                taken_at: Instant::now(),
            },
        );
    }
}

/// Probe once at startup; "git-status" is only advertised when this succeeds.
pub async fn git_available() -> bool {
    let mut command = tokio::process::Command::new("git");
    command
        .arg("--version")
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .kill_on_drop(true);
    let Ok(mut child) = command.spawn() else {
        return false;
    };
    match tokio::time::timeout(GIT_TIMEOUT, child.wait()).await {
        Ok(Ok(status)) => status.success(),
        _ => {
            stop_child(&mut child).await;
            false
        }
    }
}

// kill_on_drop signals the child but leaves reaping to the runtime, which
// may exit immediately on EOF. Wait within the request that owns the child.
// Keep shutdown bounded even if a process is stuck in uninterruptible I/O.
async fn stop_child(child: &mut Child) {
    if child.id().is_some() {
        let _ = child.start_kill();
        let _ = tokio::time::timeout(Duration::from_secs(1), child.wait()).await;
    }
}

/// Is this directory the root of a real repository?
///
/// The presence of a `.git` entry is not enough.  An empty `.git` directory —
/// left behind by a failed clone, or sitting in a shared /tmp — makes every
/// status query for everything below it fail with git's own confusing "not a
/// git repository" message, which is reported against the *tree root* the user
/// asked about rather than against the stray directory that caused it.
/// Requiring HEAD costs one stat and removes that entire class of report.
fn is_repository(dir: &Path) -> bool {
    let marker = dir.join(".git");
    match std::fs::metadata(&marker) {
        // A linked worktree or a submodule stores a `gitdir:` pointer file.
        Ok(meta) if meta.is_file() => true,
        Ok(meta) if meta.is_dir() => marker.join("HEAD").exists(),
        _ => false,
    }
}

/// Walk upward looking for a repository root (worktrees use a `.git` file).
pub fn resolve_repo_root(path: &Path) -> Option<PathBuf> {
    let mut current = Some(path);
    while let Some(dir) = current {
        if is_repository(dir) {
            return Some(dir.to_path_buf());
        }
        current = dir.parent();
    }
    None
}

pub struct RepoStatus {
    pub repo_root: PathBuf,
    pub statuses: Arc<StatusMap>,
    pub truncated: bool,
}

/// One unit of status work: a repository, plus the repo-relative directory to
/// restrict the run to.  The prefix is what makes a monorepo affordable — a
/// tree rooted at `<huge-repo>/services/api` asks about `services/api`, not
/// about the other ten thousand files, on every single save.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RepoScope {
    pub repo_root: PathBuf,
    pub prefix: Option<String>,
}

/// Every repository whose status is relevant to a tree rooted at `path`.
///
/// `resolve_repo_root` only ever walked *upward*, so a tree rooted at a
/// directory of checkouts (`~/projects`, `~/work`, any non-git container)
/// resolved to nothing and never showed a single mark.  When the upward walk
/// finds nothing, look down instead: a bounded walk that stops descending as
/// soon as it finds a repository, because a repository's own subdirectories are
/// covered by its status run.
pub fn discover_repos(path: &Path) -> Vec<RepoScope> {
    if let Some(repo_root) = resolve_repo_root(path) {
        let prefix = path
            .strip_prefix(&repo_root)
            .ok()
            .map(|rel| rel.to_string_lossy().into_owned())
            .filter(|rel| !rel.is_empty());
        return vec![RepoScope { repo_root, prefix }];
    }

    let mut found = Vec::new();
    let mut frontier = vec![(path.to_path_buf(), 0_usize)];
    while let Some((dir, depth)) = frontier.pop() {
        if found.len() >= MAX_REPOS || depth > MAX_REPO_SCAN_DEPTH {
            continue;
        }
        let Ok(entries) = std::fs::read_dir(&dir) else {
            continue;
        };
        for entry in entries.flatten() {
            if found.len() >= MAX_REPOS {
                break;
            }
            let name = entry.file_name();
            // Hidden directories are not where checkouts live, and descending
            // into `.git` itself would be both useless and enormous.
            if name.to_string_lossy().starts_with('.') {
                continue;
            }
            // `file_type` does not follow links; a link into a repo elsewhere
            // would make the walk unbounded and duplicate another root.
            if !entry.file_type().is_ok_and(|kind| kind.is_dir()) {
                continue;
            }
            let child = entry.path();
            if is_repository(&child) {
                found.push(RepoScope {
                    repo_root: child,
                    prefix: None,
                });
            } else {
                frontier.push((child, depth + 1));
            }
        }
    }
    found.sort_by(|left, right| left.repo_root.cmp(&right.repo_root));
    found
}

/// The `git status` invocation for one scope.
///
/// Split out from `repo_status` so a test can inspect the argv and the
/// environment the child would inherit without running git at all — the same
/// seam simpleline's `git_status_command` provides.
fn status_command(scope: &RepoScope) -> tokio::process::Command {
    // --no-optional-locks is a global git option and must precede the
    // subcommand; it keeps status runs from contending on index locks.
    let mut command = tokio::process::Command::new("git");
    command
        .stdin(std::process::Stdio::null())
        .arg("--no-optional-locks")
        .arg("--literal-pathspecs")
        .arg("-C")
        .arg(&scope.repo_root)
        // -uall lists files inside untracked directories so every visible
        // node can carry its own mark.
        .args(["status", "--porcelain=v2", "-z", "--untracked-files=all"])
        // Tree navigation cancels and reissues status on every cursor move, so
        // the cancelled future is the normal path.  Dropping a tokio `Child`
        // without this detaches the process instead of killing it, and each
        // abandoned `-uall` walk keeps reading the whole worktree into a pipe
        // nobody drains.  simplegit, simpleline and simpleplug all set it.
        .kill_on_drop(true);
    if let Some(prefix) = &scope.prefix {
        command.arg("--").arg(prefix);
    }
    for variable in GIT_REPOSITORY_ENV_VARS {
        command.env_remove(variable);
    }
    command
}

pub async fn repo_status(
    cache: &GitCache,
    scope: &RepoScope,
    force: bool,
    cancel: &CancellationToken,
) -> Result<RepoStatus> {
    let repo_root = scope.repo_root.clone();
    let key: CacheKey = (repo_root.clone(), scope.prefix.clone());

    let (epoch, hit) = cache.lookup(&key, force);
    if let Some(hit) = hit {
        return Ok(RepoStatus {
            repo_root,
            statuses: hit.statuses,
            truncated: hit.truncated,
        });
    }

    let (mut statuses, truncated) = run_status(scope, cancel).await?;
    aggregate_directories(&mut statuses, &repo_root);
    let statuses = Arc::new(statuses);
    cache.store(key, statuses.clone(), truncated, epoch);
    Ok(RepoStatus {
        repo_root,
        statuses,
        truncated,
    })
}

async fn run_status(scope: &RepoScope, cancel: &CancellationToken) -> Result<(StatusMap, bool)> {
    let mut child = status_command(scope)
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::piped())
        .spawn()
        .context("failed to run git status")?;
    wait_status(&mut child, &scope.repo_root, cancel).await
}

async fn wait_status(
    child: &mut Child,
    root: &Path,
    cancel: &CancellationToken,
) -> Result<(StatusMap, bool)> {
    let result = tokio::select! {
        biased;
        _ = cancel.cancelled() => Err(anyhow::anyhow!("git status cancelled")),
        _ = tokio::time::sleep(GIT_TIMEOUT) => Err(anyhow::anyhow!(
            "git status timed out after {} seconds in {}", GIT_TIMEOUT.as_secs(), root.display()
        )),
        status = read_status(child, root) => status,
    };
    if result.is_err() {
        stop_child(child).await;
    }
    result
}

async fn read_status(child: &mut Child, root: &Path) -> Result<(StatusMap, bool)> {
    let stdout = child.stdout.take().context("missing git stdout")?;
    let stderr = child.stderr.take().context("missing git stderr")?;
    // Drain both pipes concurrently, even once we have enough entries. Git
    // must still be able to exit and report a late error.
    let (result, diagnostic, exit) = tokio::try_join!(
        parse_porcelain_v2(BufReader::new(stdout), root),
        read_diagnostic(stderr),
        child.wait(),
    )?;
    if !exit.success() {
        bail!(
            "git status failed: {}",
            String::from_utf8_lossy(&diagnostic).trim()
        );
    }
    Ok(result)
}

async fn read_diagnostic(mut stderr: impl AsyncRead + Unpin) -> io::Result<Vec<u8>> {
    let mut message = Vec::new();
    (&mut stderr)
        .take(MAX_GIT_STDERR_BYTES as u64)
        .read_to_end(&mut message)
        .await?;
    io::copy(&mut stderr, &mut io::sink()).await?;
    Ok(message)
}

/// Parse NUL-separated porcelain v2 without buffering the entire worktree.
async fn parse_porcelain_v2(
    mut stdout: impl AsyncBufRead + Unpin,
    repo_root: &Path,
) -> io::Result<(StatusMap, bool)> {
    let mut statuses = StatusMap::new();
    let mut field = Vec::new();
    let mut skip_original = false;
    loop {
        field.clear();
        let bytes = (&mut stdout)
            .take(MAX_STATUS_FIELD_BYTES as u64 + 1)
            .read_until(0, &mut field)
            .await?;
        if bytes == 0 && !skip_original {
            break;
        }
        if field.pop() != Some(0) || (skip_original && field.is_empty()) {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "oversized or incomplete git status field",
            ));
        }
        // A rename's second field may itself look like a status record.
        if skip_original {
            skip_original = false;
            continue;
        }
        skip_original = field.starts_with(b"2 ");
        let record = String::from_utf8_lossy(&field);
        let Some((code, rel_path)) = parse_record(&record) else {
            continue;
        };
        // Untracked directories arrive as "dir/"; keys must not carry the
        // trailing slash or the Vim side cannot match its node paths.
        let abs = repo_root.join(rel_path.trim_end_matches('/'));
        let path = abs.to_string_lossy();
        if statuses.len() >= MAX_STATUS_ENTRIES && !statuses.contains_key(path.as_ref()) {
            io::copy(&mut stdout, &mut io::sink()).await?;
            return Ok((statuses, true));
        }
        statuses.insert(path.into_owned(), code);
    }
    Ok((statuses, false))
}

/// Returns (code, relative path) for one porcelain v2 record.
fn parse_record(record: &str) -> Option<(String, &str)> {
    let mut fields = record.split(' ');
    match fields.next()? {
        "?" => Some(("U".to_owned(), record.get(2..)?)),
        "u" => {
            // u <XY> <sub> <m1..m3> <mW> <h1> <h2> <h3> <path>
            let path = record.splitn(11, ' ').nth(10)?;
            Some(("C".to_owned(), path))
        }
        kind @ ("1" | "2") => {
            let xy = fields.next()?;
            let mut chars = xy.chars();
            let index = chars.next()?;
            let worktree = chars.next()?;
            let mut code = String::new();
            if index != '.' {
                code.push('S');
            }
            match worktree {
                '.' => {}
                'D' => code.push('D'),
                _ => code.push('M'),
            }
            if code.is_empty() {
                return None;
            }
            let field_count = if kind == "1" { 9 } else { 10 };
            let path = record.splitn(field_count, ' ').nth(field_count - 1)?;
            Some((code, path))
        }
        _ => None,
    }
}

fn code_priority(code: &str) -> u8 {
    if code.contains('C') {
        4
    } else if code.contains('M') || code.contains('D') {
        3
    } else if code.contains('S') {
        2
    } else {
        1
    }
}

fn priority_code(priority: u8) -> &'static str {
    match priority {
        4 => "C",
        3 => "M",
        2 => "S",
        _ => "U",
    }
}

fn aggregate_directories(statuses: &mut StatusMap, repo_root: &Path) {
    let mut dir_priority: HashMap<&Path, u8> = HashMap::new();
    for (path, code) in statuses.iter() {
        let priority = code_priority(code);
        let mut current = Path::new(path).parent();
        while let Some(dir) = current {
            let slot = dir_priority.entry(dir).or_insert(0);
            // A previous visit already propagated this priority or higher
            // to every ancestor. Only a promotion needs to climb further.
            if *slot >= priority {
                break;
            }
            *slot = priority;
            if dir == repo_root {
                break;
            }
            current = dir.parent();
        }
    }
    // Borrow prefixes during the walk, then own each distinct directory
    // once before modifying the map that holds the original paths.
    let directories: Vec<_> = dir_priority
        .into_iter()
        .map(|(dir, priority)| (dir.to_string_lossy().into_owned(), priority))
        .collect();
    for (dir, priority) in directories {
        statuses
            .entry(dir)
            .or_insert_with(|| priority_code(priority).to_owned());
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(unix)]
    #[tokio::test]
    async fn cancelled_status_reaps_the_child_before_the_request_finishes() {
        let mut child = tokio::process::Command::new("sleep")
            .arg("300")
            .kill_on_drop(true)
            .stdout(std::process::Stdio::piped())
            .stderr(std::process::Stdio::piped())
            .spawn()
            .unwrap();
        let cancel = CancellationToken::new();
        cancel.cancel();
        let error = wait_status(&mut child, Path::new("."), &cancel)
            .await
            .unwrap_err();
        assert!(error.to_string().contains("cancelled"));
        assert!(child.id().is_none(), "the child has not been reaped");
    }

    #[tokio::test]
    async fn streaming_status_handles_split_renames_and_multibyte_names() {
        let bytes =
            "2 R. N... 100644 100644 100644 abc abc R100 new 名.txt\0? old.txt\0? dir/a b\0";
        let input = BufReader::with_capacity(1, bytes.as_bytes());
        let (statuses, truncated) = parse_porcelain_v2(input, Path::new("/repo")).await.unwrap();
        assert!(!truncated);
        assert_eq!(statuses.len(), 2);
        assert_eq!(statuses["/repo/new 名.txt"], "S");
        assert_eq!(statuses["/repo/dir/a b"], "U");
    }

    #[tokio::test]
    async fn status_truncation_needs_an_extra_record_and_drains_the_pipe() {
        let mut data = Vec::new();
        for index in 0..MAX_STATUS_ENTRIES {
            data.extend_from_slice(format!("? {index}\0").as_bytes());
        }
        // Git can report the same path twice, e.g. after git rm --cached.
        data.extend_from_slice(b"? 0\0");
        for excess in [false, true] {
            if excess {
                data.extend_from_slice(b"? excess\0");
                // The rest of the stream must be drained, not parsed or retained.
                data.extend(std::iter::repeat_n(b'x', MAX_STATUS_FIELD_BYTES * 4));
            }
            let mut source = data.as_slice();
            let (statuses, truncated) = parse_porcelain_v2(&mut source, Path::new("/repo"))
                .await
                .unwrap();
            assert!(source.is_empty());
            assert_eq!(statuses.len(), MAX_STATUS_ENTRIES);
            assert_eq!(truncated, excess);
        }
    }

    #[tokio::test]
    async fn malformed_fields_and_diagnostics_have_independent_bounds() {
        let rename = b"2 R. N... 100644 100644 100644 abc abc R100 new.txt\0";
        let error = parse_porcelain_v2(rename.as_slice(), Path::new("/repo"))
            .await
            .unwrap_err();
        assert_eq!(error.kind(), io::ErrorKind::InvalidData);

        let rename = b"2 R. N... 100644 100644 100644 abc abc R100 new\0\0";
        assert!(
            parse_porcelain_v2(&rename[..], Path::new("/repo"))
                .await
                .is_err()
        );

        let data = vec![b'x'; MAX_STATUS_FIELD_BYTES * 2];
        let mut source = data.as_slice();
        let error = parse_porcelain_v2(&mut source, Path::new("/repo"))
            .await
            .unwrap_err();
        assert_eq!(error.kind(), io::ErrorKind::InvalidData);
        assert_eq!(data.len() - source.len(), MAX_STATUS_FIELD_BYTES + 1);
        let mut source = data.as_slice();
        assert_eq!(
            read_diagnostic(&mut source).await.unwrap().len(),
            MAX_GIT_STDERR_BYTES
        );
        assert!(source.is_empty());
    }

    #[test]
    fn watch_events_reject_stale_status_and_changing_roots_bounds_the_cache() {
        let cache = GitCache::default();
        let statuses = Arc::new(StatusMap::new());
        let key = (PathBuf::from("/repo"), None);
        let (epoch, _) = cache.lookup(&key, false);
        cache.store(key.clone(), statuses.clone(), false, epoch);
        assert!(cache.lookup(&key, false).1.is_some());
        assert!(cache.lookup(&key, true).1.is_none());
        cache.mark_all_dirty();
        cache.store(key.clone(), statuses.clone(), false, epoch);
        let (epoch, hit) = cache.lookup(&key, false);
        assert!(hit.is_none());
        for i in 0..MAX_REPOS + 2 {
            let scope = (key.0.clone(), Some(i.to_string()));
            cache.store(scope.clone(), statuses.clone(), false, epoch);
            assert!(cache.lookup(&scope, false).1.is_some());
        }
        assert_eq!(cache.repos.lock().unwrap().map.len(), MAX_REPOS);
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn git_status_is_scoped_to_a_literal_directory_name() {
        if !git_available().await {
            return;
        }
        let temp = tempfile::tempdir().unwrap();
        let repo = temp.path();
        let mut init = tokio::process::Command::new("git");
        for variable in GIT_REPOSITORY_ENV_VARS {
            init.env_remove(variable);
        }
        assert!(
            init.current_dir(repo)
                .args(["init", "-q"])
                .status()
                .await
                .unwrap()
                .success()
        );
        // Without --literal-pathspecs Git treats this as an exclusion and
        // reports changes from the rest of the worktree too.
        let root = repo.join(":!skip");
        std::fs::create_dir(&root).unwrap();
        std::fs::write(root.join("wanted"), "x").unwrap();
        std::fs::write(repo.join("outside"), "x").unwrap();
        let scope = discover_repos(&root).remove(0);
        let (statuses, truncated) = run_status(&scope, &CancellationToken::new()).await.unwrap();
        assert!(!truncated);
        assert_eq!(statuses.len(), 1);
        assert_eq!(statuses[root.join("wanted").to_str().unwrap()], "U");
    }

    #[test]
    fn porcelain_records_map_to_codes() {
        assert_eq!(parse_record("? new.txt"), Some(("U".to_owned(), "new.txt")));
        assert_eq!(
            parse_record("1 .M N... 100644 100644 100644 abc def src/main.rs"),
            Some(("M".to_owned(), "src/main.rs"))
        );
        assert_eq!(
            parse_record("1 M. N... 100644 100644 100644 abc def staged.rs"),
            Some(("S".to_owned(), "staged.rs"))
        );
        assert_eq!(
            parse_record("1 MM N... 100644 100644 100644 abc def both.rs"),
            Some(("SM".to_owned(), "both.rs"))
        );
        assert_eq!(
            parse_record("1 .D N... 100644 100644 000000 abc def gone.rs"),
            Some(("D".to_owned(), "gone.rs"))
        );
        assert_eq!(
            parse_record("u UU N... 100644 100644 100644 100644 a b c conflict.rs"),
            Some(("C".to_owned(), "conflict.rs"))
        );
        // Clean XY is not a status.
        assert_eq!(
            parse_record("1 .. N... 100644 100644 100644 abc def clean.rs"),
            None
        );
    }

    #[test]
    fn record_paths_may_contain_spaces() {
        assert_eq!(
            parse_record("1 .M N... 100644 100644 100644 abc def a name with spaces.txt"),
            Some(("M".to_owned(), "a name with spaces.txt"))
        );
        assert_eq!(
            parse_record("? spaced dir/file name.txt"),
            Some(("U".to_owned(), "spaced dir/file name.txt"))
        );
    }

    #[test]
    fn directories_aggregate_the_highest_priority_status() {
        let repo = Path::new("/repo");
        let mut statuses = StatusMap::new();
        statuses.insert("/repo/src/deep/mod.rs".to_owned(), "M".to_owned());
        statuses.insert("/repo/src/other.rs".to_owned(), "U".to_owned());
        statuses.insert("/repo/docs/x.md".to_owned(), "C".to_owned());
        aggregate_directories(&mut statuses, repo);

        assert_eq!(
            statuses.get("/repo/src/deep").map(String::as_str),
            Some("M")
        );
        assert_eq!(statuses.get("/repo/src").map(String::as_str), Some("M"));
        assert_eq!(statuses.get("/repo/docs").map(String::as_str), Some("C"));
        assert_eq!(statuses.get("/repo").map(String::as_str), Some("C"));
    }

    #[test]
    fn sibling_changes_propagate_promotions_through_shared_directories() {
        let mut statuses = StatusMap::new();
        for branch in ["src", "文档", "tests"] {
            for i in 0..64 {
                statuses.insert(format!("/repo/app/{branch}/nested/{i}"), "U".into());
            }
        }
        statuses.insert("/repo/app/src/nested/staged".into(), "S".into());
        statuses.insert("/repo/app/src/nested/changed".into(), "SM".into());
        statuses.insert("/repo/app/文档/nested/conflict".into(), "C".into());
        // An explicit file status wins at its own path, but a descendant
        // still contributes its priority to the parent directory.
        statuses.insert("/repo/app/文档".into(), "D".into());
        aggregate_directories(&mut statuses, Path::new("/repo"));

        assert_eq!(statuses["/repo/app/src/nested/changed"], "SM");
        assert_eq!(statuses["/repo/app/src/nested"], "M");
        assert_eq!(statuses["/repo/app/src"], "M");
        assert_eq!(statuses["/repo/app/tests"], "U");
        assert_eq!(statuses["/repo/app/文档/nested"], "C");
        assert_eq!(statuses["/repo/app/文档"], "D");
        assert_eq!(statuses["/repo/app"], "C");
        assert_eq!(statuses["/repo"], "C");
        assert!(!statuses.contains_key("/"));
    }

    #[test]
    fn a_bare_dot_git_directory_is_not_a_repository() {
        let directory = tempfile::tempdir().unwrap();
        let stray = directory.path().join("stray");
        std::fs::create_dir_all(stray.join(".git")).unwrap();
        assert!(
            !is_repository(&stray),
            "an empty .git directory must not be mistaken for a repository"
        );

        std::fs::write(stray.join(".git/HEAD"), b"ref: refs/heads/main\n").unwrap();
        assert!(is_repository(&stray));

        let linked = directory.path().join("linked");
        std::fs::create_dir_all(&linked).unwrap();
        std::fs::write(linked.join(".git"), b"gitdir: /elsewhere\n").unwrap();
        assert!(
            is_repository(&linked),
            "a worktree pointer file is a repository"
        );
    }

    #[test]
    fn discovery_finds_every_repository_below_a_plain_container() {
        let directory = tempfile::tempdir().unwrap();
        let container = directory.path().join("projects");
        for name in ["alpha", "nested/beta"] {
            let repo = container.join(name).join(".git");
            std::fs::create_dir_all(&repo).unwrap();
            std::fs::write(repo.join("HEAD"), b"ref: refs/heads/main\n").unwrap();
        }
        // A repository's own subdirectories are covered by its status run, so
        // the walk must not descend into one and report it twice.
        std::fs::create_dir_all(container.join("alpha/sub/.git")).unwrap();
        std::fs::write(
            container.join("alpha/sub/.git/HEAD"),
            b"ref: refs/heads/main\n",
        )
        .unwrap();

        let found = discover_repos(&container);
        let roots: Vec<PathBuf> = found.iter().map(|scope| scope.repo_root.clone()).collect();
        assert_eq!(
            roots,
            vec![container.join("alpha"), container.join("nested/beta")]
        );
        assert!(found.iter().all(|scope| scope.prefix.is_none()));
    }

    #[test]
    fn a_root_below_a_repository_carries_its_relative_prefix() {
        let directory = tempfile::tempdir().unwrap();
        let repo = directory.path().join("repo");
        std::fs::create_dir_all(repo.join(".git")).unwrap();
        std::fs::write(repo.join(".git/HEAD"), b"ref: refs/heads/main\n").unwrap();
        std::fs::create_dir_all(repo.join("services/api")).unwrap();

        let found = discover_repos(&repo.join("services/api"));
        assert_eq!(found.len(), 1);
        assert_eq!(found[0].repo_root, repo);
        assert_eq!(found[0].prefix.as_deref(), Some("services/api"));

        // At the repository root there is nothing to scope to.
        assert_eq!(discover_repos(&repo)[0].prefix, None);
    }

    /// `git commit` exports GIT_DIR and GIT_INDEX_FILE into its editor, and
    /// GIT_DIR beats the discovery `-C` drives.  Without this the tree opened
    /// inside that Vim reports the committing repository's status for every
    /// other repository, and refreshes that repository's live index doing it.
    #[test]
    fn the_status_command_clears_repository_override_environment() {
        let scope = RepoScope {
            repo_root: PathBuf::from("/repo"),
            prefix: None,
        };
        let command = status_command(&scope);
        let environment: Vec<_> = command.as_std().get_envs().collect();
        for variable in GIT_REPOSITORY_ENV_VARS {
            assert!(
                environment.iter().any(|(key, value)| {
                    *key == std::ffi::OsStr::new(variable) && value.is_none()
                }),
                "{variable} is still inherited by git status"
            );
        }
    }

    /// Tree navigation cancels and reissues status on every cursor move, so the
    /// dropped future is the normal path.  Without `kill_on_drop` each dropped
    /// `status -uall` is detached and keeps walking the whole worktree into a
    /// pipe nobody reads, and nothing ever stops it.
    #[test]
    fn the_status_command_kills_its_child_when_the_request_is_dropped() {
        let command = status_command(&RepoScope {
            repo_root: PathBuf::from("/repo"),
            prefix: None,
        });
        assert!(
            command.get_kill_on_drop(),
            "a cancelled git status must not outlive its request"
        );
    }

    #[test]
    fn the_status_command_still_scopes_and_keeps_its_porcelain_flags() {
        let scoped = status_command(&RepoScope {
            repo_root: PathBuf::from("/repo"),
            prefix: Some("services/api".to_owned()),
        });
        let args: Vec<String> = scoped
            .as_std()
            .get_args()
            .map(|arg| arg.to_string_lossy().into_owned())
            .collect();
        assert_eq!(
            args,
            vec![
                "--no-optional-locks",
                "--literal-pathspecs",
                "-C",
                "/repo",
                "status",
                "--porcelain=v2",
                "-z",
                "--untracked-files=all",
                "--",
                "services/api",
            ]
        );

        let unscoped = status_command(&RepoScope {
            repo_root: PathBuf::from("/repo"),
            prefix: None,
        });
        assert!(
            !unscoped
                .as_std()
                .get_args()
                .any(|arg| arg == std::ffi::OsStr::new("--")),
            "an unscoped run must not carry an empty pathspec"
        );
    }

    #[test]
    fn aggregation_stops_at_the_repo_root() {
        let repo = Path::new("/repo");
        let mut statuses = StatusMap::new();
        statuses.insert("/repo/a.txt".to_owned(), "M".to_owned());
        aggregate_directories(&mut statuses, repo);

        assert_eq!(statuses.get("/repo").map(String::as_str), Some("M"));
        assert!(!statuses.contains_key("/"));
    }
}
