use crate::git::GitCache;
use crate::protocol::Event;
use crate::scan::ScanCache;
use crate::server::{EventTx, send_event};
use anyhow::{Context, Result, bail};
use notify::{
    EventKind, RecommendedWatcher, RecursiveMode, Watcher,
    event::{AccessKind, AccessMode},
};
use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tokio::sync::mpsc;
use tokio::time::{Instant, sleep, sleep_until};

pub const MAX_WATCHES: usize = 512;
const QUIET_WINDOW: Duration = Duration::from_millis(200);
const HARD_DEADLINE: Duration = Duration::from_millis(500);

type WatchedDirs = Arc<Mutex<HashSet<PathBuf>>>;

#[derive(Default)]
struct PendingChanges {
    dirs: HashSet<PathBuf>,
    ignore_scopes: HashSet<PathBuf>,
}

impl PendingChanges {
    fn record(&mut self, event: &notify::Event, watched: &HashSet<PathBuf>) -> bool {
        if event.need_rescan() {
            // Queue overflow can lose both ordinary edits and ignore changes.
            // The platform may provide no path at all in this case.
            self.dirs.extend(watched.iter().cloned());
            self.ignore_scopes.extend(watched.iter().cloned());
            return !watched.is_empty();
        }

        let mut touched = false;
        for path in &event.paths {
            // Removing or renaming an expanded directory changes *both* its
            // own listing and its entry in the parent. Never stop at the child.
            for dir in std::iter::once(path.as_path()).chain(path.parent()) {
                if watched.contains(dir) {
                    touched = true;
                    if !self.dirs.contains(dir) {
                        self.dirs.insert(dir.to_owned());
                    }
                    self.ignore_scopes.extend(ignore_scope(path, dir));
                }
            }
        }
        touched
    }
}

pub(crate) fn listing_can_change(kind: EventKind) -> bool {
    // The daemon itself opens and reads the directories and ignore files it
    // watches. Forwarding those accesses indefinitely requeues its own scans.
    !matches!(kind, EventKind::Access(access) if access != AccessKind::Close(AccessMode::Write))
}

fn ignore_scope(path: &Path, dir: &Path) -> Option<PathBuf> {
    match path.file_name().and_then(|name| name.to_str()) {
        Some(".gitignore" | ".ignore") => Some(dir.to_path_buf()),
        Some("exclude") => {
            // Preserve invalidation for other files named exclude, while
            // recognizing the repository scope of a watched .git/info file.
            let scope = dir
                .parent()
                .filter(|git| dir.ends_with("info") && git.ends_with(".git"))
                .and_then(Path::parent)
                .unwrap_or(dir);
            Some(scope.to_path_buf())
        }
        _ => None,
    }
}

fn add_policy_watches(
    dirs: &mut HashSet<PathBuf>,
    scopes: &HashSet<PathBuf>,
    watched: &HashSet<PathBuf>,
) {
    if !scopes.is_empty() {
        dirs.extend(
            watched
                .iter()
                .filter(|dir| scopes.iter().any(|scope| dir.starts_with(scope)))
                .cloned(),
        );
    }
}

fn sorted_paths(paths: HashSet<PathBuf>) -> Vec<String> {
    let mut paths: Vec<_> = paths
        .into_iter()
        .map(|dir| dir.to_string_lossy().into_owned())
        .collect();
    paths.sort_unstable();
    paths
}

/// Non-recursive per-directory watcher. Coalesce on the callback thread so a
/// build touching thousands of files only needs one pending path per directory.
/// The channel carries a single wakeup, never one allocated message per edit.
pub struct WatchService {
    watcher: RecommendedWatcher,
    watched: WatchedDirs,
    scan_cache: ScanCache,
    policy: Option<crate::watch_policy::PolicyWatcher>,
}

impl WatchService {
    /// Returns None when the platform watcher cannot be created; callers must
    /// then leave the "watch" capability unadvertised.
    pub fn start(out: EventTx, git_cache: GitCache, scan_cache: ScanCache) -> Option<WatchService> {
        let watched: WatchedDirs = Arc::new(Mutex::new(HashSet::new()));
        let pending = Arc::new(Mutex::new(PendingChanges::default()));
        let (wake, rx) = mpsc::channel(1);
        let policy_wake = wake.clone();
        let policy_pending = pending.clone();
        let policy = crate::watch_policy::PolicyWatcher::new(move |root| {
            if let Ok(mut changes) = policy_pending.lock() {
                changes.dirs.insert(root.clone());
                changes.ignore_scopes.insert(root);
                let _ = policy_wake.try_send(());
            }
        });
        let handler_watched = watched.clone();
        let handler_pending = pending.clone();
        let watcher = notify::recommended_watcher(move |event: notify::Result<notify::Event>| {
            let Ok(event) = event else {
                return;
            };
            if !listing_can_change(event.kind) {
                return;
            }
            let Ok(watched) = handler_watched.lock() else {
                return;
            };
            if let Ok(mut changes) = handler_pending.lock()
                && changes.record(&event, &watched)
            {
                // A full channel means a wakeup is already pending. The
                // debouncer takes the entire set under the same lock.
                let _ = wake.try_send(());
            }
        })
        .ok()?;

        tokio::spawn(debounce_fs_events(
            rx,
            pending,
            out,
            git_cache,
            scan_cache.clone(),
            watched.clone(),
        ));
        Some(WatchService {
            watcher,
            watched,
            scan_cache,
            policy,
        })
    }

    pub fn has_policy_watch(&self) -> bool {
        self.policy.is_some()
    }

    pub fn set_policy_watch(&mut self, root: Option<&Path>) -> Result<()> {
        self.policy
            .as_mut()
            .context("ignore policy watching is unavailable")?
            .set_scope(root)
    }

    pub fn watch(&mut self, path: &Path) -> Result<()> {
        {
            let watched = self.watched.lock().expect("watched set poisoned");
            if watched.contains(path) {
                return Ok(());
            }
            if watched.len() >= MAX_WATCHES {
                bail!("too many watched directories (limit {MAX_WATCHES})");
            }
        }
        self.watcher
            .watch(path, RecursiveMode::NonRecursive)
            .with_context(|| format!("failed to watch directory: {}", path.display()))?;
        self.watched
            .lock()
            .expect("watched set poisoned")
            .insert(path.to_path_buf());
        Ok(())
    }

    pub fn unwatch(&mut self, path: &Path) {
        let was_watched = self
            .watched
            .lock()
            .expect("watched set poisoned")
            .remove(path);
        if was_watched {
            // Unwatch after removal so late events for this path are dropped.
            let _ = self.watcher.unwatch(path);
        }
        // Without a watch there is no invalidation signal, so the cached
        // listing must go too.
        self.scan_cache.evict_dir(path);
    }

    pub fn is_watched(&self, path: &Path) -> bool {
        self.watched
            .lock()
            .expect("watched set poisoned")
            .contains(path)
    }
}

async fn debounce_fs_events(
    mut rx: mpsc::Receiver<()>,
    pending: Arc<Mutex<PendingChanges>>,
    out: EventTx,
    git_cache: GitCache,
    scan_cache: ScanCache,
    watched: WatchedDirs,
) {
    while rx.recv().await.is_some() {
        let deadline = Instant::now() + HARD_DEADLINE;
        loop {
            tokio::select! {
                biased;
                _ = sleep_until(deadline) => break,
                _ = sleep(QUIET_WINDOW) => break,
                more = rx.recv() => if more.is_none() { break },
            }
        }

        let PendingChanges {
            mut dirs,
            ignore_scopes,
        } = {
            let Ok(mut changes) = pending.lock() else {
                return;
            };
            // A callback racing the timer may already have queued a wakeup
            // for changes included in this batch.
            let _ = rx.try_recv();
            std::mem::take(&mut *changes)
        };
        if !ignore_scopes.is_empty() {
            scan_cache.clear();
        } else {
            scan_cache.evict_dirs(&dirs);
        }
        // Any filesystem change may move git state; refresh on next query.
        git_cache.mark_all_dirty();

        // Keep active descendants in the existing field for older clients.
        // New clients also receive the roots to expire collapsed caches.
        if let Ok(watched) = watched.lock() {
            add_policy_watches(&mut dirs, &ignore_scopes, &watched);
        }
        if send_event(
            &out,
            &Event::FsEvent {
                dirs: sorted_paths(dirs),
                ignore_scopes: sorted_paths(ignore_scopes),
            },
        )
        .await
        .is_err()
        {
            return;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_do_not_refresh_but_write_closes_do() {
        assert!(!listing_can_change(EventKind::Access(AccessKind::Read)));
        assert!(!listing_can_change(EventKind::Access(AccessKind::Open(
            AccessMode::Any
        ))));
        assert!(!listing_can_change(EventKind::Access(AccessKind::Close(
            AccessMode::Read
        ))));
        assert!(listing_can_change(EventKind::Access(AccessKind::Close(
            AccessMode::Write
        ))));
        assert!(listing_can_change(EventKind::Modify(
            notify::event::ModifyKind::Any
        )));
    }

    #[test]
    fn ignore_changes_include_watched_descendants_but_not_siblings() {
        assert_eq!(
            ignore_scope(Path::new("/work/src/.gitignore"), Path::new("/work/src")),
            Some("/work/src".into())
        );
        assert_eq!(
            ignore_scope(
                Path::new("/work/.git/info/exclude"),
                Path::new("/work/.git/info")
            ),
            Some("/work".into())
        );
        assert_eq!(
            ignore_scope(Path::new("/work/src/main.rs"), Path::new("/work/src")),
            None
        );
        let mut dirs = HashSet::from([PathBuf::from("/work/src")]);
        let watched = ["/work", "/work/src", "/work/src/nested", "/work/src-other"]
            .into_iter()
            .map(PathBuf::from)
            .collect();
        add_policy_watches(&mut dirs, &HashSet::new(), &watched);
        assert_eq!(sorted_paths(dirs.clone()), ["/work/src"]);
        add_policy_watches(
            &mut dirs,
            &HashSet::from([PathBuf::from("/work/src")]),
            &watched,
        );
        assert_eq!(sorted_paths(dirs), ["/work/src", "/work/src/nested"]);
    }

    #[test]
    fn repeated_changes_coalesce_and_removing_an_expanded_child_refreshes_its_parent() {
        let watched = HashSet::from([PathBuf::from("/repo"), PathBuf::from("/repo/src")]);
        let mut changes = PendingChanges::default();
        let event = |path: &str| notify::Event::new(EventKind::Any).add_path(path.into());

        assert!(!changes.record(&event("/repo/other/x"), &watched));
        assert!(!changes.record(&event("/elsewhere"), &watched));
        for i in 0..1_000 {
            assert!(changes.record(&event(&format!("/repo/src/{i}")), &watched));
        }
        assert_eq!(sorted_paths(changes.dirs.clone()), ["/repo/src"]);
        assert!(changes.record(&event("/repo/src/.ignore"), &watched));
        assert!(changes.record(&event("/repo/src"), &watched));
        assert_eq!(sorted_paths(changes.dirs), ["/repo", "/repo/src"]);
        assert_eq!(sorted_paths(changes.ignore_scopes), ["/repo/src"]);
    }

    #[test]
    fn a_pathless_rescan_invalidates_all_watched_listings_and_rules() {
        let watched = HashSet::from([PathBuf::from("/repo"), PathBuf::from("/repo/src")]);
        let mut changes = PendingChanges::default();
        let overflow = notify::Event::new(EventKind::Other).set_flag(notify::event::Flag::Rescan);
        assert!(changes.record(&overflow, &watched));
        assert_eq!(changes.dirs, watched);
        assert_eq!(changes.ignore_scopes, watched);
    }
}
