use grep_matcher::Matcher;
use grep_searcher::{BinaryDetection, SearcherBuilder, sinks::UTF8};
use ignore::{WalkBuilder, WalkState, overrides::OverrideBuilder};
use jvide_io::{EventTx, EventWriter, read_request_line};
use nucleo_matcher::{
    Config, Matcher as NucleoMatcher, Utf32Str,
    pattern::{CaseMatching, Normalization, Pattern},
};
use serde::{Deserialize, Serialize};
use std::{
    cmp::Reverse,
    collections::{BTreeMap, BinaryHeap, HashMap},
    io,
    path::{Path, PathBuf},
    sync::{
        Arc, Mutex, Weak,
        atomic::{AtomicBool, AtomicUsize, Ordering},
    },
    time::{Duration, Instant},
};
use tokio::{
    io::{AsyncRead, AsyncWrite, BufReader},
    sync::RwLock,
};
use tokio_util::sync::CancellationToken;

mod cache_epochs;
use cache_epochs::{RootEpoch, RootEpochs, affected, mutation_paths};

// ─────────────────── Protocol ───────────────────

#[derive(Debug, Deserialize)]
#[serde(tag = "type")]
enum Request {
    #[serde(rename = "files")]
    Files {
        id: u64,
        root: String,
        #[serde(default)]
        query: String,
        #[serde(default = "default_max")]
        max: usize,
        #[serde(default)]
        hidden: bool,
        #[serde(default)]
        no_ignore: bool,
        #[serde(default)]
        include_globs: Vec<String>,
        #[serde(default)]
        exclude_globs: Vec<String>,
        #[serde(default)]
        narrow_globs: Vec<String>,
        /// Worker threads for the walk and the scoring; 0 means "one per
        /// core".  An older daemon ignores the field, and an older plugin
        /// omits it, so both directions land on the default.
        #[serde(default)]
        threads: usize,
    },
    #[serde(rename = "grep")]
    Grep {
        id: u64,
        root: String,
        pattern: String,
        #[serde(default)]
        regex: bool,
        #[serde(default)]
        word_regexp: bool,
        #[serde(default)]
        ignore_case: bool,
        #[serde(default = "default_max")]
        max: usize,
        #[serde(default)]
        hidden: bool,
        #[serde(default)]
        no_ignore: bool,
        #[serde(default)]
        include_globs: Vec<String>,
        #[serde(default)]
        exclude_globs: Vec<String>,
        #[serde(default)]
        narrow_globs: Vec<String>,
        /// Opt in to partial `done: false` batches.  The plugin sets it only
        /// after the handshake advertises `stream`, so an older plugin paired
        /// with this daemon keeps getting exactly one reply per request.
        #[serde(default)]
        stream: bool,
        /// Opt in to sharing the file finder's list of the tree instead of
        /// walking it again, and to publishing this grep's own walk into it.
        /// Off by default so an older plugin — which cannot know the list is
        /// at most CACHE_TTL_SECS old — keeps walking for every request.
        #[serde(default)]
        file_cache: bool,
        /// Opt in to bounded, complete long lines for selection and export.
        #[serde(default)]
        extended_lines: bool,
        #[serde(default)]
        threads: usize,
    },
    #[serde(rename = "invalidate_files")]
    InvalidateFiles { id: u64, paths: Vec<String> },
    #[serde(rename = "cancel")]
    Cancel { id: u64 },
    /// Capability handshake.  The Vim side sends this once per daemon start and
    /// gates optional features on the answer, so an older daemon paired with a
    /// newer plugin degrades instead of misbehaving.
    #[serde(rename = "ping")]
    Ping {
        #[serde(default)]
        id: u64,
    },
}

fn default_max() -> usize {
    200
}

/// How many worker threads a request may use.
///
/// The walk and the scoring were both pinned at `num_cpus().min(8)`: a
/// deliberate cap when eight cores was a big machine, and three quarters of a
/// 32-core box left idle now.  0 (the default) means one per core; an explicit
/// value is clamped to something a stray configuration cannot turn into
/// thousands of threads.
fn worker_threads(requested: usize) -> usize {
    const MAX_THREADS: usize = 64;
    if requested == 0 {
        num_cpus::get().clamp(1, MAX_THREADS)
    } else {
        requested.clamp(1, MAX_THREADS)
    }
}

/// Bumped whenever the wire format changes in a way the Vim side must know
/// about.  v1 was the implicit, un-negotiated format.  v4 added streamed grep
/// batches and the `total_exact` field on `grep_result`.
const PROTOCOL_VERSION: u32 = 4;

#[derive(Debug, Serialize)]
#[serde(tag = "type")]
enum Event {
    #[serde(rename = "files_result")]
    FilesResult {
        id: u64,
        items: Vec<FileItem>,
        done: bool,
        total: usize,
        capped: bool,
        elapsed_ms: u128,
    },
    #[serde(rename = "grep_result")]
    GrepResult {
        id: u64,
        items: Vec<GrepItem>,
        done: bool,
        total: usize,
        capped: bool,
        /// False when the scan ceiling stopped the walk, which makes `total` a
        /// lower bound.  The Vim side defaults it to true, so an older daemon
        /// — which reports `total == items.len()` and can only ever render
        /// `200+ results` — keeps its old, non-committal wording.
        total_exact: bool,
        elapsed_ms: u128,
    },
    #[serde(rename = "files_invalidated")]
    FilesInvalidated { id: u64 },
    #[serde(rename = "error")]
    Error { id: u64, message: String },
    #[serde(rename = "pong")]
    Pong {
        id: u64,
        protocol_version: u32,
        version: &'static str,
        capabilities: BTreeMap<&'static str, bool>,
    },
}

fn capabilities() -> BTreeMap<&'static str, bool> {
    BTreeMap::from([
        ("files", true),
        ("grep", true),
        ("word_regexp", true),
        ("cancel", true),
        ("match_indices", true),
        ("path_globs", true),
        ("narrow_globs", true),
        ("stream", true),
        ("grep_cache", true),
        ("extended_lines", true),
        ("invalidate_files", true),
    ])
}

#[derive(Debug, Serialize, Clone)]
struct FileItem {
    path: String,
    score: i64,
    /// Char indices into `path` matched by the query, for highlighting.
    indices: Vec<usize>,
}

/// The derived ordering is load-bearing, not incidental: the fields are laid
/// out so that `Ord` *is* the (path, lnum, col) result order, which lets a
/// bounded heap keep exactly the first `max` results a complete sort would
/// have produced.  Reordering these fields silently reorders the panel.
#[derive(Debug, Serialize, Clone, PartialEq, Eq, PartialOrd, Ord)]
struct GrepItem {
    path: String,
    lnum: usize,
    col: usize,
    /// 1-based exclusive byte offset in the original line, even if clipped.
    col_end: usize,
    text: String,
    /// Original bytes omitted before a leading ellipsis.
    #[serde(skip_serializing_if = "Option::is_none")]
    skipped: Option<usize>,
    /// Omitted for incomplete lines and for non-editable matches. A consumer
    /// must never treat one legacy (col, col_end) as all hits on the line.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    spans: Vec<[usize; 2]>,
    #[serde(skip)]
    truncated: bool,
}

/// Cap stored line length so minified/generated files don't flood the UI.
const MAX_LINE_BYTES: usize = 512;
// Preserve the 512-byte excerpt for older clients and oversized rows.
// At most 1 MiB of longer source lines may enter a single response.
const MAX_EDIT_BYTES: usize = 4096;
const MAX_LONG_ROWS: usize = 256;

// Keep a dense regex from expanding every byte of 5,000 rows into a JSON
// array. Navigation still works when a line is too dense for a batch edit.
const MAX_SPANS_PER_LINE: usize = 64;

fn grep_line(line: &str, start: usize, end: usize) -> (String, Option<usize>) {
    if line.len() <= MAX_LINE_BYTES {
        return (line.to_owned(), None);
    }
    // Keep short matches whole and center the excerpt around them. A
    // match larger than the budget still needs its beginning visible.
    let mut left = if end <= MAX_LINE_BYTES {
        0
    } else {
        let context = MAX_LINE_BYTES.saturating_sub(end - start) / 2;
        start
            .saturating_sub(context)
            .min(line.len() - MAX_LINE_BYTES)
    };
    // Round toward the hit first. Rounding back at the start of a
    // trailing window could otherwise discard the line's last glyph.
    while left < start && !line.is_char_boundary(left) {
        left += 1;
    }
    while !line.is_char_boundary(left) {
        left -= 1;
    }
    let mut right = (left + MAX_LINE_BYTES).min(line.len());
    while !line.is_char_boundary(right) {
        right -= 1;
    }
    let before = if left > 0 { "…" } else { "" };
    let after = if right < line.len() { "…" } else { "" };
    (
        format!("{before}{}{after}", &line[left..right]),
        (left > 0).then_some(left),
    )
}

impl GrepItem {
    fn fill_spans(&mut self, matcher: &grep_regex::RegexMatcher, long_rows: &mut usize) {
        if self.truncated {
            return;
        }
        // Apply the global budget in sorted order so worker scheduling
        // never decides which rows can be selected.
        if self.text.len() > MAX_LINE_BYTES {
            if *long_rows == MAX_LONG_ROWS {
                (self.text, self.skipped) = grep_line(&self.text, self.col - 1, self.col_end - 1);
                self.truncated = true;
                return;
            }
            *long_rows += 1;
        }
        if self.col >= self.col_end {
            return;
        }
        let mut spans = Vec::new();
        let mut complete = true;
        let result = matcher.find_iter(self.text.as_bytes(), |m| {
            if m.is_empty() || spans.len() >= MAX_SPANS_PER_LINE {
                complete = false;
                return false;
            }
            spans.push([m.start() + 1, m.end() + 1]);
            true
        });
        if result.is_ok() && complete && spans.first() == Some(&[self.col, self.col_end]) {
            self.spans = spans;
        }
    }
}

// ─────────────────── File cache ───────────────────

const CACHE_TTL_SECS: u64 = 30;

/// Upper bound on how many distinct roots stay cached.  The daemon outlives
/// every search, and each entry retains the full path list of a project; left
/// alone the map grew for the whole session, since the TTL only decided
/// whether an entry was *fresh*, never whether it was still worth keeping.
/// Four keys exist per root (hidden × no_ignore), so this holds a handful of
/// projects with their toggles.
const CACHE_MAX_ROOTS: usize = 16;

struct CacheEntry {
    root: PathBuf,
    files: Arc<Vec<String>>,
    created: Instant,
}

#[derive(Default)]
struct CacheState {
    entries: HashMap<String, CacheEntry>,
    epochs: RootEpochs,
}

type FileCache = Arc<RwLock<CacheState>>;

async fn invalidate_file_cache(cache: &FileCache, paths: &[PathBuf]) {
    let mut state = cache.write().await;
    state
        .entries
        .retain(|_, entry| !affected(&entry.root, paths));
    state.epochs.invalidate(paths);
}

struct TrackedRoot {
    path: PathBuf,
    epoch: RootEpoch,
}

async fn begin_file_search(cache: &FileCache, raw_root: &str) -> Result<TrackedRoot, String> {
    let path = validate_root(raw_root)?;
    let epoch = cache.write().await.epochs.begin(&path);
    Ok(TrackedRoot { path, epoch })
}

/// Drop entries that can no longer be served from cache, then enforce the
/// size bound by evicting the oldest.  Called while inserting, so the write
/// lock is already held and the cost is paid on a path that just walked a
/// whole directory tree.
fn prune_cache(cache: &mut HashMap<String, CacheEntry>) {
    cache.retain(|_, entry| entry.created.elapsed().as_secs() < CACHE_TTL_SECS);
    while cache.len() > CACHE_MAX_ROOTS {
        let Some(oldest) = cache
            .iter()
            .min_by_key(|(_, entry)| entry.created)
            .map(|(key, _)| key.clone())
        else {
            break;
        };
        cache.remove(&oldest);
    }
}

/// Everything that decides which files a walk yields, and how many threads
/// yield them. Only the thread count is independent of the cached file list.
struct WalkOptions<'a> {
    hidden: bool,
    no_ignore: bool,
    include_globs: &'a [String],
    exclude_globs: &'a [String],
    narrow_globs: &'a [String],
    threads: usize,
}

impl WalkOptions<'_> {
    fn builder(&self, root: &Path) -> Result<WalkBuilder, String> {
        if self.include_globs.len() + self.exclude_globs.len() + self.narrow_globs.len()
            > MAX_PATH_GLOBS
        {
            return Err(format!("too many path globs (maximum {MAX_PATH_GLOBS})"));
        }
        let mut builder = WalkBuilder::new(root);
        builder
            .hidden(!self.hidden)
            .threads(worker_threads(self.threads))
            .overrides(build_path_overrides(
                root,
                self.include_globs,
                self.exclude_globs,
            )?);
        if !self.narrow_globs.is_empty() {
            // Positive overrides can admit ignored files and combine by OR.
            // A panel refinement must only remove files. Apply each pattern
            // independently after the normal walker rules, before reading
            // files for grep. Keep parent directories available to descend.
            let mut filters = Vec::with_capacity(self.narrow_globs.len());
            for glob in self.narrow_globs {
                let filter = build_path_overrides(root, std::slice::from_ref(glob), &[])?;
                if filter.num_whitelists() == 0 {
                    return Err(format!("invalid include glob {glob:?}: expected a pattern"));
                }
                filters.push(filter);
            }
            builder.filter_entry(move |entry| {
                entry.file_type().is_some_and(|kind| kind.is_dir())
                    || filters
                        .iter()
                        .all(|filter| filter.matched(entry.path(), false).is_whitelist())
            });
        }
        if self.no_ignore {
            builder
                .ignore(false)
                .git_ignore(false)
                .git_global(false)
                .git_exclude(false);
        }
        Ok(builder)
    }
}

/// The cache key for one set of walk options.
///
/// Grep now reads and writes the same cache as the file finder, so the key has
/// to be derived in exactly one place: two callers that disagreed by a field
/// would share an entry that does not describe the same tree.
fn walk_cache_key(
    root_path: &std::path::Path,
    options: &WalkOptions<'_>,
) -> Result<String, String> {
    serde_json::to_string(&(
        root_path.to_string_lossy(),
        options.hidden,
        options.no_ignore,
        options.include_globs,
        options.exclude_globs,
        options.narrow_globs,
    ))
    .map_err(|error| format!("could not build file-cache key: {error}"))
}

/// The cached file list for these walk options, if a fresh one exists.
///
/// Never walks.  A caller that misses here does what it did unconditionally
/// before — walk — so a cold cache costs nothing but the lookup.
async fn cached_files(
    cache: &FileCache,
    root: &TrackedRoot,
    key: &str,
) -> Option<Arc<Vec<String>>> {
    let state = cache.read().await;
    let entry = state.entries.get(key)?;
    (root.epoch.is_current()
        && entry.root == root.path
        && entry.created.elapsed().as_secs() < CACHE_TTL_SECS)
        .then(|| Arc::clone(&entry.files))
}

async fn publish_files(
    cache: &FileCache,
    root: &TrackedRoot,
    key: String,
    files: Arc<Vec<String>>,
    token: &CancellationToken,
) -> bool {
    let mut state = cache.write().await;
    if !root.epoch.is_current() || token.is_cancelled() {
        return false;
    }
    state.entries.insert(
        key,
        CacheEntry {
            root: root.path.clone(),
            files,
            created: Instant::now(),
        },
    );
    prune_cache(&mut state.entries);
    true
}

async fn get_or_walk_files(
    cache: &FileCache,
    root: &TrackedRoot,
    options: &WalkOptions<'_>,
    token: &CancellationToken,
) -> Result<Option<Arc<Vec<String>>>, String> {
    let root_path = root.path.clone();
    let cache_key = walk_cache_key(&root_path, options)?;
    // The key includes the complete validated glob snapshot. Compile it
    // only on a cache miss, not on every keystroke.
    if let Some(files) = cached_files(cache, root, &cache_key).await {
        return Ok(Some(files));
    }
    if !root.epoch.is_current() || token.is_cancelled() {
        return Ok(None);
    }

    let builder = options.builder(&root_path)?;
    let token_clone = token.clone();
    let epoch = root.epoch.clone();
    let files = tokio::task::spawn_blocking(move || {
        walk_files(&builder, &root_path, &token_clone, Some(&epoch), None, true)
    })
    .await
    .map_err(|e| format!("file scan failed: {e}"))?;

    let Some(files) = files else {
        return Ok(None);
    };

    let files = Arc::new(files);
    Ok(
        publish_files(cache, root, cache_key, Arc::clone(&files), token)
            .await
            .then_some(files),
    )
}

// Keep one small batch per visitor instead of sending every path through an
// unbounded channel and draining the entire queue into a second allocation.
const PATH_BATCH_SIZE: usize = 256;

struct PathBatch<'a> {
    paths: &'a Mutex<Vec<String>>,
    pending: Vec<String>,
}

impl PathBatch<'_> {
    fn push(&mut self, path: &str) {
        self.pending.push(path.to_owned());
        if self.pending.len() == PATH_BATCH_SIZE {
            self.flush();
        }
    }

    fn flush(&mut self) {
        if !self.pending.is_empty() {
            self.paths
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .append(&mut self.pending);
        }
    }
}

impl Drop for PathBatch<'_> {
    fn drop(&mut self) {
        self.flush();
    }
}

/// File finding, live grep, and deterministic replay must all see exactly
/// the same project-relative names. With collection disabled, grep borrows
/// each path directly from the directory entry and allocates no list.
fn walk_files(
    builder: &WalkBuilder,
    root: &Path,
    token: &CancellationToken,
    epoch: Option<&RootEpoch>,
    scan: Option<&GrepScan>,
    collect: bool,
) -> Option<Vec<String>> {
    let paths = collect.then(|| Mutex::new(Vec::new()));
    let cancelled = || token.is_cancelled() || epoch.is_some_and(|e| !e.is_current());
    builder.build_parallel().run(|| {
        let mut batch = paths.as_ref().map(|paths| PathBatch {
            paths,
            pending: Vec::new(),
        });
        let mut grep = scan.map(|s| (s, new_searcher(), s.matcher_for_worker()));
        Box::new(move |entry| {
            // After the ceiling, only a cache-producing walk needs to keep
            // collecting paths for replay. No worker should open more files.
            if cancelled() || (!collect && scan.is_some_and(GrepScan::hit_ceiling)) {
                return WalkState::Quit;
            }
            let Ok(entry) = entry else {
                return WalkState::Continue;
            };
            if !entry.file_type().is_some_and(|kind| kind.is_file()) {
                return WalkState::Continue;
            }
            let path = entry.path();
            // JSON paths must round-trip. Lossy replacement could alias a
            // different file both in Vim and when reopening a cached hit.
            let Some(rel) = path.strip_prefix(root).ok().and_then(Path::to_str) else {
                return WalkState::Continue;
            };
            if let Some((scan, searcher, matcher)) = &mut grep
                && !scan.hit_ceiling()
            {
                scan.visit(searcher, matcher, path, rel, token);
            }
            if let Some(batch) = &mut batch {
                batch.push(rel);
            }
            WalkState::Continue
        })
    });
    if cancelled() {
        return None;
    }
    let mut files = paths?.into_inner().unwrap();
    files.sort_unstable();
    Some(files)
}

fn validate_root(root: &str) -> Result<PathBuf, String> {
    let path = PathBuf::from(root);
    let canonical = path
        .canonicalize()
        .map_err(|e| format!("cannot access root {root:?}: {e}"))?;
    if !canonical.is_dir() {
        return Err(format!("search root is not a directory: {root}"));
    }
    Ok(canonical)
}

const MAX_PATH_GLOBS: usize = 256;
const MAX_PATH_GLOB_BYTES: usize = 4096;

/// Build one native `ignore` override set for both file finding and grep.
/// Positive overrides are includes; a leading `!` turns a pattern into an
/// exclusion.  The Vim API keeps those in separate lists so a typo cannot
/// silently invert a filter.
fn build_path_overrides(
    root: &std::path::Path,
    include_globs: &[String],
    exclude_globs: &[String],
) -> Result<ignore::overrides::Override, String> {
    let mut builder = OverrideBuilder::new(root);
    for (kind, patterns) in [("include", include_globs), ("exclude", exclude_globs)] {
        for pattern in patterns {
            if pattern.is_empty() {
                return Err(format!("{kind} glob must not be empty"));
            }
            if pattern.len() > MAX_PATH_GLOB_BYTES {
                return Err(format!("{kind} glob exceeds {MAX_PATH_GLOB_BYTES} bytes"));
            }
            if pattern.starts_with('!') {
                return Err(format!(
                    "{kind} glob {pattern:?} must not start with !; use the separate exclude list"
                ));
            }
            let override_pattern = if kind == "exclude" {
                format!("!{pattern}")
            } else {
                pattern.clone()
            };
            builder
                .add(&override_pattern)
                .map_err(|error| format!("invalid {kind} glob {pattern:?}: {error}"))?;
        }
    }
    builder
        .build()
        .map_err(|error| format!("could not build path globs: {error}"))
}

// ─────────────────── Fuzzy matching ───────────────────

/// Fewest candidates worth handing to a thread of its own.  Scoring a short
/// path is a few hundred nanoseconds, so splitting a small list costs more in
/// thread setup than it saves.
const FUZZY_CHUNK_MIN: usize = 2_000;

// Per daemon, eight slots of at most 64 KiB of candidates (64-bit host),
// 60 KiB of ranked rows and highlights, and 256 query bytes each. Boxed
// slices keep the retained capacity exact. No file names or walks are copied.
const MAX_REFINEMENTS: usize = 8;
const MAX_REFINEMENT_HITS: usize = 8192;
const MAX_REFINEMENT_PAGE: usize = 60 * 1024;
const MAX_REFINEMENT_QUERY: usize = 256;

struct RankedRow {
    index: usize,
    score: i64,
    highlights_end: usize,
}

struct SavedQuery {
    files: Weak<Vec<String>>,
    query: Box<str>,
    total: usize,
    // Only a complete set can narrow another query. The ranked prefix
    // remains useful for exact repeats even if the full set was too big.
    hits: Option<Box<[usize]>>,
    rows: Box<[RankedRow]>,
    highlights: Box<[usize]>,
}

impl SavedQuery {
    fn covers(&self, query: &str, max: usize) -> bool {
        self.query.as_ref() == query && self.rows.len() >= self.total.min(max)
    }

    fn replay(
        &self,
        files: &[String],
        max: usize,
        token: &CancellationToken,
    ) -> Option<(Vec<FileItem>, usize)> {
        let mut start = 0;
        let mut items = Vec::with_capacity(max.min(self.total));
        for row in self.rows.iter().take(max) {
            if token.is_cancelled() {
                return None;
            }
            items.push(FileItem {
                path: files[row.index].clone(),
                score: row.score,
                indices: self.highlights[start..row.highlights_end].to_vec(),
            });
            start = row.highlights_end;
        }
        Some((items, self.total))
    }
}

#[derive(Default)]
struct FileRefinement {
    recent: Vec<Arc<SavedQuery>>,
}

impl FileRefinement {
    // A single plain ASCII fuzzy atom is monotone under insertion.
    // Adding an uppercase letter can tighten smart case, but never relax
    // it. Operators, escapes and grapheme changes need a fresh ranking.
    fn eligible(query: &str) -> bool {
        query
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"._/-".contains(&b))
    }

    fn lookup(
        &mut self,
        files: &Arc<Vec<String>>,
        query: &str,
        max: usize,
        plain: bool,
    ) -> Option<Arc<SavedQuery>> {
        let walk = Arc::downgrade(files);
        let mut best = None;
        let mut count = usize::MAX;
        for (i, saved) in self.recent.iter().enumerate().rev() {
            // TTL expiry, changed walk options or a tree mutation can
            // give the very same root a different set of path indices.
            if !saved.files.ptr_eq(&walk) {
                continue;
            }
            if saved.covers(query, max) {
                best = Some(i);
                break;
            }
            // The old text may be a subsequence anywhere in the new one,
            // e.g. "sf" -> "src/foo". Prefer the smallest complete set.
            if plain
                && saved.hits.is_some()
                && saved.total < count
                && saved.query.len() <= query.len()
            {
                let mut bytes = query.bytes();
                if saved.query.bytes().all(|b| bytes.any(|next| next == b)) {
                    count = saved.total;
                    best = Some(i);
                }
            }
        }
        let saved = self.recent.remove(best?);
        self.recent.push(Arc::clone(&saved));
        Some(saved)
    }

    fn remember(&mut self, saved: SavedQuery) {
        self.recent.retain(|entry| {
            entry.files.strong_count() > 0
                && !(entry.files.ptr_eq(&saved.files) && entry.query == saved.query)
        });
        if self.recent.len() == MAX_REFINEMENTS {
            self.recent.remove(0);
        }
        self.recent.push(Arc::new(saved));
    }
}

// A literal project-relative path wins even if its name contains fuzzy
// operators. Keep the score above every u32 score returned by Pattern.
const EXACT_FILE_SCORE: i64 = u32::MAX as i64 + 1;

// The worst retained match is at the top of the heap. Borrow each path
// from the cached list: no allocation per hit, even for a one-letter query
// that matches every file in a large project.
type ScoredPath<'a> = (Reverse<i64>, &'a str, usize);

#[derive(Default)]
struct FilePage<'a> {
    best: BinaryHeap<ScoredPath<'a>>,
    total: usize,
    hits: Vec<usize>,
}

impl<'a> FilePage<'a> {
    fn keep(&mut self, item: ScoredPath<'a>, max: usize) {
        if self.best.len() < max {
            self.best.push(item);
        } else if let Some(mut worst) = self.best.peek_mut()
            && item < *worst
        {
            *worst = item;
        }
    }

    fn merge(&mut self, other: Self, max: usize) {
        self.total += other.total;
        if self.total <= MAX_REFINEMENT_HITS {
            self.hits.extend(other.hits);
        }
        for item in other.best {
            self.keep(item, max);
        }
    }
}

// In nucleo 0.3.1 Utf32Str::new reuses the original bytes if each
// grapheme *starts* with ASCII. For a decomposed accent (e + U+0301)
// this counts its UTF-8 bytes as extra characters and shifts subsequent
// highlights in Vim. Only use the byte fast path for truly ASCII paths.
fn path_text<'a>(path: &'a str, buf: &'a mut Vec<char>) -> Utf32Str<'a> {
    if path.is_ascii() {
        return Utf32Str::Ascii(path.as_bytes());
    }
    fill_unicode_path(path, buf);
    Utf32Str::Unicode(buf)
}

// Keep the segmenter's stack frame off the ASCII fast path.
#[inline(never)]
fn fill_unicode_path(path: &str, buf: &mut Vec<char>) {
    // Adjacent ASCII bytes always start separate graphemes except for CRLF.
    // Keep CR and one ASCII byte on either side of the non-ASCII span in
    // the segmenter: a combining mark can attach to the preceding letter,
    // and a Unicode prepend character can attach to the following one.
    let bytes = path.as_bytes();
    let boundary = |&b: &u8| !b.is_ascii() || b == b'\r';
    let start = bytes.iter().position(boundary).unwrap().saturating_sub(1);
    let end = (bytes.iter().rposition(boundary).unwrap() + 2).min(bytes.len());
    buf.clear();
    buf.extend(bytes[..start].iter().copied().map(char::from));
    buf.extend(nucleo_matcher::chars::graphemes(&path[start..end]));
    buf.extend(bytes[end..].iter().copied().map(char::from));
}

/// Score one slice of the candidate list.  `None` means the search was
/// cancelled — a superseded keystroke — and nothing downstream should run.
fn score_range<'a>(
    files: &'a [String],
    candidates: impl Iterator<Item = usize>,
    track: bool,
    query: &str,
    pattern: &Pattern,
    max: usize,
    token: &CancellationToken,
) -> Option<FilePage<'a>> {
    let mut matcher = NucleoMatcher::new(Config::DEFAULT.match_paths());
    let mut buf = Vec::new();
    let mut page = FilePage::default();
    for (offset, index) in candidates.enumerate() {
        if offset % 1024 == 0 && token.is_cancelled() {
            return None;
        }
        let path = &files[index];
        let score = if path == query {
            EXACT_FILE_SCORE
        } else {
            let haystack = path_text(path, &mut buf);
            let Some(score) = pattern.score(haystack, &mut matcher) else {
                continue;
            };
            i64::from(score)
        };
        page.total += 1;
        if track && page.total <= MAX_REFINEMENT_HITS {
            page.hits.push(index);
        }
        page.keep((Reverse(score), path, index), max);
    }
    Some(page)
}

fn fuzzy_filter(
    files: &Arc<Vec<String>>,
    query: &str,
    max: usize,
    threads: usize,
    token: &CancellationToken,
    refinement: &Mutex<FileRefinement>,
) -> Option<(Vec<FileItem>, usize)> {
    if token.is_cancelled() {
        return None;
    }
    if query.is_empty() {
        let items = files
            .iter()
            .take(max)
            .map(|p| FileItem {
                path: p.clone(),
                score: 0,
                indices: Vec::new(),
            })
            .collect();
        return Some((items, files.len()));
    }

    let remember = files.len() >= FUZZY_CHUNK_MIN && query.len() <= MAX_REFINEMENT_QUERY;
    let track = remember && FileRefinement::eligible(query);
    let saved = if remember {
        refinement
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .lookup(files, query, max, track)
    } else {
        None
    };
    if let Some(entry) = &saved
        && entry.covers(query, max)
    {
        return entry.replay(files, max, token);
    }
    let previous = saved.as_ref().and_then(|entry| entry.hits.as_deref());
    let count = previous.map_or(files.len(), <[usize]>::len);
    if count == 0 {
        return Some((Vec::new(), 0));
    }
    let pattern = Pattern::parse(query, CaseMatching::Smart, Normalization::Smart);
    let score = |range: std::ops::Range<usize>| {
        let indices = range.map(|i| previous.map_or(i, |hits| hits[i]));
        score_range(files, indices, track, query, &pattern, max, token)
    };

    // A hit outside its worker's top max already has max better hits in
    // that slice alone. Merging only the retained pages therefore gives
    // the global top max, with the same score and path tie-breaks.
    let workers = worker_threads(threads).min(count.div_ceil(FUZZY_CHUNK_MIN).max(1));
    let page = if workers <= 1 {
        score(0..count)?
    } else {
        let chunk = count.div_ceil(workers);
        std::thread::scope(|scope| {
            let handles: Vec<_> = (0..count)
                .step_by(chunk)
                .map(|start| scope.spawn(move || score(start..(start + chunk).min(count))))
                .collect();
            let mut merged = FilePage::default();
            for handle in handles {
                // A panicking scorer is a bug, not a result: propagate it
                // to the request's blocking task instead of dropping a reply.
                let partial = handle.join().unwrap()?;
                if token.is_cancelled() {
                    return None;
                }
                merged.merge(partial, max);
            }
            Some(merged)
        })?
    };

    // Only the surviving page is materialized and needs highlight positions.
    let mut matcher = NucleoMatcher::new(Config::DEFAULT.match_paths());
    let mut buf = Vec::new();
    let mut idx_buf: Vec<u32> = Vec::new();
    let mut items: Vec<FileItem> = Vec::with_capacity(page.best.len());
    let mut rows = Vec::new();
    let mut highlights = Vec::new();
    for (Reverse(score), path, index) in page.best.into_sorted_vec() {
        if token.is_cancelled() {
            return None;
        }
        idx_buf.clear();
        let haystack = path_text(path, &mut buf);
        let indices = if score == EXACT_FILE_SCORE {
            // Same indexing as fuzzy matches, including combining marks.
            (0..haystack.len()).collect()
        } else if pattern
            .indices(haystack, &mut matcher, &mut idx_buf)
            .is_some()
        {
            idx_buf.sort_unstable();
            idx_buf.dedup();
            idx_buf.iter().map(|&i| i as usize).collect()
        } else {
            Vec::new()
        };
        // Once a row exceeds the byte budget, no later row may enter
        // this prefix. Larger page requests will simply rank again.
        if remember
            && rows.len() == items.len()
            && (rows.len() + 1) * size_of::<RankedRow>()
                + (highlights.len() + indices.len()) * size_of::<usize>()
                <= MAX_REFINEMENT_PAGE
        {
            highlights.extend_from_slice(&indices);
            rows.push(RankedRow {
                index,
                score,
                highlights_end: highlights.len(),
            });
        }
        items.push(FileItem {
            path: path.to_owned(),
            score,
            indices,
        });
    }
    // Never use a truncated page as the next query's candidate list.
    // Concurrent requests can only evict another valid refinement.
    if remember && !token.is_cancelled() {
        let saved = SavedQuery {
            files: Arc::downgrade(files),
            query: query.into(),
            total: page.total,
            hits: (track && page.hits.len() == page.total).then(|| page.hits.into_boxed_slice()),
            rows: rows.into_boxed_slice(),
            highlights: highlights.into_boxed_slice(),
        };
        refinement
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .remember(saved);
    }
    Some((items, page.total))
}

// ─────────────────── Grep ───────────────────

#[derive(Clone)]
struct GrepOptions {
    is_regex: bool,
    word_regexp: bool,
    ignore_case: bool,
    max: usize,
    hidden: bool,
    no_ignore: bool,
    include_globs: Vec<String>,
    exclude_globs: Vec<String>,
    narrow_globs: Vec<String>,
    /// Whether the caller wants this walk's file list back, to share with the
    /// file finder's cache.  False is the opt-out (`g:simplefinder_grep_cache
    /// = 0`, and every plugin too old to send the field), and it has to make
    /// the walk *cheaper*: nothing consumes the list on that path, so building
    /// one is pure overhead the option exists to avoid.
    file_cache: bool,
    extended_lines: bool,
    /// 0 means one worker per core; see worker_threads().
    threads: usize,
}

/// What a grep walk found.
///
/// `total` counts every match the walk saw, not just the ones that fit into
/// `items`, so the panel can say `200/5312 results` instead of an
/// unfalsifiable `200+`.
#[derive(Default)]
struct GrepOutcome {
    items: Vec<GrepItem>,
    total: usize,
    /// False once the scan ceiling stopped the walk; `total` is then a lower
    /// bound and `items` is whatever the walk had reached, so callers must not
    /// present either as complete.
    total_exact: bool,
    /// Every file the walk visited, sorted, when — and only when — the walk ran
    /// to completion.  A grep that had to walk anyway has produced exactly the
    /// list `get_or_walk_files` would have produced, so handing it back lets
    /// the caller warm the shared cache and spare the *next* keystroke its
    /// walk.  `None` after a cached scan (there was no walk) and after a walk
    /// that stopped early (the list would be a partial tree, which must never
    /// be cached as if it were whole).
    walked: Option<Vec<String>>,
}

/// How many matches a single query may scan before the walk gives up counting.
///
/// Counting every match is what makes the reported total honest, but `.` as a
/// regex over a monorepo matches every line of every file, and a user who
/// asked for 200 results does not want to pay for a full read of the tree.
/// The ceiling scales with the request so a deliberately large `max` still
/// gets a proportionate scan, with a floor that keeps ordinary queries — which
/// are nowhere near it — exact and therefore fully deterministic.
const GREP_SCAN_CEILING_FACTOR: usize = 50;
const GREP_SCAN_CEILING_MIN: usize = 10_000;

/// Shortest gap between two streamed repaints.  The walk finds matches far
/// faster than a human can read them, and every batch costs Vim a full panel
/// render, so batching is what makes streaming cheaper than not streaming.
const STREAM_INTERVAL: Duration = Duration::from_millis(80);

/// Where a streaming grep sends a partial result: `(items, total, total_exact)`.
///
/// Every batch is a *snapshot* of the best results so far, never an append.
/// The bounded heap can promote a match found late into the middle of the
/// order, so appending would paint rows in walk order and then reshuffle them
/// under the user at the end; a snapshot only ever refines.  That is also why
/// dropping a batch is harmless — the next one supersedes it — which lets the
/// sink stay non-blocking.
type GrepSink = Arc<dyn Fn(Vec<GrepItem>, usize, bool) + Send + Sync>;

/// One grep in progress: the shared best-of set, the counters, and the
/// per-file work itself.
///
/// A grep can get its candidate files two ways — by walking the tree, or by
/// reading the list a recent walk already produced — and what happens *inside*
/// each file is identical either way.  Keeping that half here means the two
/// strategies cannot drift apart on ordering, on the scan ceiling, or on when
/// a streamed batch goes out.
struct GrepScan {
    /// Cloned per worker: `grep_searcher` wants an owned matcher and a
    /// `Searcher` of its own per thread, and cloning a compiled regex is far
    /// cheaper than compiling it again.
    matcher: grep_regex::RegexMatcher,
    /// Worker threads used to append into a shared Vec in walk-completion
    /// order, and the drain truncated that unordered Vec *before* sorting: the
    /// 200 results a user saw for a common term were a scheduling-dependent
    /// subset that differed between two identical queries, and `<C-q>`
    /// exported whichever one that run happened to produce.  A bounded
    /// max-heap keeps exactly the `max` smallest items under `GrepItem`'s
    /// (path, lnum, col) ordering — the same set a full sort-then-truncate
    /// would have produced — without ever holding more than `max` items.
    best: Mutex<BinaryHeap<GrepItem>>,
    total: AtomicUsize,
    ceiling_hit: AtomicBool,
    last_flush: Mutex<Instant>,
    stream: Option<GrepSink>,
    max_results: usize,
    ceiling: usize,
    extended_lines: bool,
}

// Expressions with text anchors (\A, \z) or explicit line breaks cannot
// use grep's fast line matcher. In CRLF mode the slow searcher removes
// exactly "\r\n", leaving a lone LF on Unix lines in mixed files.
struct LogicalLine<'a>(&'a grep_regex::RegexMatcher);

impl Matcher for LogicalLine<'_> {
    type Captures = grep_matcher::NoCaptures;
    type Error = grep_matcher::NoError;

    fn find_at(&self, line: &[u8], at: usize) -> Result<Option<grep_matcher::Match>, Self::Error> {
        self.0.find_at(line.strip_suffix(b"\n").unwrap_or(line), at)
    }

    fn new_captures(&self) -> Result<Self::Captures, Self::Error> {
        Ok(grep_matcher::NoCaptures::new())
    }
}

/// A sparse or absent match can leave the sink silent for an entire file.
/// Check between reads too, including when another worker hits the ceiling.
struct GrepReader<'a, R> {
    inner: R,
    scan: &'a GrepScan,
    token: &'a CancellationToken,
}

impl<R: io::Read> io::Read for GrepReader<'_, R> {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if !self.scan.running(self.token) {
            // EOF would make the searcher match a partial last line. Abort
            // this file without emitting a match or retrying the read.
            return Err(io::Error::other("grep stopped"));
        }
        self.inner.read(buf)
    }
}

impl GrepScan {
    fn new(
        matcher: grep_regex::RegexMatcher,
        max_results: usize,
        ceiling: usize,
        extended_lines: bool,
        stream: Option<GrepSink>,
    ) -> Self {
        GrepScan {
            matcher,
            best: Mutex::new(BinaryHeap::new()),
            total: AtomicUsize::new(0),
            ceiling_hit: AtomicBool::new(false),
            // Backdated so the very first file with matches paints
            // immediately; the point of streaming is that a cold scan over a
            // monorepo shows something in milliseconds rather than after the
            // last file is read.
            last_flush: Mutex::new(
                Instant::now()
                    .checked_sub(STREAM_INTERVAL)
                    .unwrap_or_else(Instant::now),
            ),
            stream,
            max_results,
            ceiling,
            extended_lines,
        }
    }

    /// True while the scan should keep going.
    fn running(&self, token: &CancellationToken) -> bool {
        !token.is_cancelled() && !self.ceiling_hit.load(Ordering::Relaxed)
    }

    fn hit_ceiling(&self) -> bool {
        self.ceiling_hit.load(Ordering::Relaxed)
    }

    fn matcher_for_worker(&self) -> grep_regex::RegexMatcher {
        self.matcher.clone()
    }

    // Once full, the worst retained path can only improve. If it already
    // sorts before this file, no row in this file can survive. Equal names
    // must still compete on line and column.
    fn may_place(&self, rel: &str) -> bool {
        if self.total.load(Ordering::Relaxed) < self.max_results {
            return true;
        }
        let heap = self.best.lock().unwrap_or_else(|e| e.into_inner());
        heap.len() < self.max_results || heap.peek().is_some_and(|last| rel <= last.path.as_str())
    }

    /// Search one file and fold its matches into the best-of set.
    ///
    /// `rel` is the path as the panel will show it — relative to the search
    /// root — which is also the first key of the result ordering, so it has to
    /// be derived the same way whether it came from a walk or from the cache.
    fn visit(
        &self,
        searcher: &mut grep_searcher::Searcher,
        matcher: &grep_regex::RegexMatcher,
        path: &std::path::Path,
        rel: &str,
        token: &CancellationToken,
    ) -> bool {
        let Ok(file) = std::fs::File::open(path) else {
            return false;
        };
        // search_path uses this same streaming decoder for our non-mmap,
        // single-line searcher. Keep BOM, binary and line handling there.
        let reader = GrepReader {
            inner: file,
            scan: self,
            token,
        };
        let mut local_items: Vec<GrepItem> = Vec::new();
        let mut local_total: usize = 0;
        let mut keep = self.max_results;
        let mut long_rows = 0;
        let sink = UTF8(|lnum, line: &str| {
            local_total += 1;
            // Check once, on the first match. Files with no matches
            // never touch the heap, and count-only hits avoid a second
            // regex search, line clipping and path/text allocations.
            if local_total == 1 && !self.may_place(rel) {
                keep = 0;
            }
            // Matches arrive in ascending line order within one file, so
            // its first `max_results` are the only ones that can survive
            // the global ordering; the rest are only counted.  Reading on
            // past that point is what makes `total` honest, and the file
            // is open either way.
            if local_items.len() < keep {
                // The searcher passes the terminator to its sink. Use
                // the same logical line for anchors, columns and spans.
                let line = line
                    .strip_suffix("\r\n")
                    .or_else(|| line.strip_suffix('\n'))
                    .unwrap_or(line);
                let (col, col_end) = matcher
                    .find(line.as_bytes())
                    .ok()
                    .flatten()
                    .map(|m| (m.start() + 1, m.end() + 1))
                    .unwrap_or((1, 1));
                // Later long lines in this file cannot win a slot in
                // the global prefix. Bound each worker's temporary list too.
                let extended = self.extended_lines
                    && line.len() > MAX_LINE_BYTES
                    && line.len() <= MAX_EDIT_BYTES
                    && long_rows < MAX_LONG_ROWS;
                let (text, skipped) = if extended {
                    long_rows += 1;
                    (line.to_owned(), None)
                } else {
                    grep_line(line, col - 1, col_end - 1)
                };
                local_items.push(GrepItem {
                    path: rel.to_string(),
                    lnum: lnum as usize,
                    col,
                    col_end,
                    text,
                    skipped,
                    spans: Vec::new(),
                    truncated: !extended && line.len() > MAX_LINE_BYTES,
                });
            }
            // One pathological file must not outrun the global ceiling on
            // its own, so bound this scan too.
            Ok(local_total < self.ceiling && self.running(token))
        });
        if matcher.line_terminator().is_some() {
            let _ = searcher.search_reader(matcher, reader, sink);
        } else {
            let _ = searcher.search_reader(LogicalLine(matcher), reader, sink);
        }

        if local_total == 0 || token.is_cancelled() {
            return false;
        }
        let seen = self.total.fetch_add(local_total, Ordering::Relaxed) + local_total;
        if seen >= self.ceiling {
            self.ceiling_hit.store(true, Ordering::Relaxed);
        }

        if !local_items.is_empty() {
            let mut heap = self.best.lock().unwrap_or_else(|e| e.into_inner());
            for item in local_items {
                if heap.len() < self.max_results {
                    heap.push(item);
                } else if let Some(mut worst) = heap.peek_mut() {
                    // Workers may have improved the cutoff since may_place.
                    // Later matches from this file cannot rank any higher.
                    if item >= *worst {
                        break;
                    }
                    *worst = item;
                }
            }
        }

        // Even count-only files can advance the displayed total.
        // Repaint at most every STREAM_INTERVAL.  `last_flush` is taken before
        // `best` here and never the other way round, so the two locks cannot
        // deadlock against each other.
        let Some(sink) = &self.stream else {
            return true;
        };
        let snapshot = {
            let mut last = self.last_flush.lock().unwrap_or_else(|e| e.into_inner());
            if last.elapsed() < STREAM_INTERVAL {
                None
            } else {
                *last = Instant::now();
                Some(
                    self.best
                        .lock()
                        .unwrap_or_else(|e| e.into_inner())
                        .clone()
                        .into_sorted_vec(),
                )
            }
        };
        if let Some(mut items) = snapshot {
            let mut long_rows = 0;
            for item in &mut items {
                if token.is_cancelled() {
                    return true;
                }
                item.fill_spans(matcher, &mut long_rows);
            }
            sink(
                items,
                self.total.load(Ordering::Relaxed),
                !self.ceiling_hit.load(Ordering::Relaxed),
            );
        }
        true
    }

    /// Skip sorting and span generation for a superseded query. Its
    /// caller discards the response and must not publish a partial walk.
    fn finish(&self, token: &CancellationToken, walked: Option<Vec<String>>) -> GrepOutcome {
        if token.is_cancelled() {
            return GrepOutcome::default();
        }
        let heap = std::mem::take(&mut *self.best.lock().unwrap_or_else(|e| e.into_inner()));
        // Only enumerate matches on retained rows, outside the heap lock.
        // Counting a broad query across a large tree stays one hit per line.
        let mut items = heap.into_sorted_vec();
        let mut long_rows = 0;
        for item in &mut items {
            if token.is_cancelled() {
                return GrepOutcome::default();
            }
            item.fill_spans(&self.matcher, &mut long_rows);
        }
        GrepOutcome {
            items,
            total: self.total.load(Ordering::Relaxed),
            total_exact: !self.ceiling_hit.load(Ordering::Relaxed),
            walked,
        }
    }
}

/// Grep the files a recent walk already found.
///
/// Interactive grep sends one request per keystroke, and each of those used to
/// re-walk the whole tree — re-reading every .gitignore and stat-ing every
/// directory — before it could read a single file.  When the shared cache
/// still holds a list built with these exact walk options, the tree is already
/// known and only the reading is left.
/// Incremental file-set refinement for interactive literal grep.
///
/// Typing `f` -> `fo` -> `foo` over the exact same cached file snapshot only
/// needs to search files that matched the shorter exact query. Bound the
/// cache to a small recent window and tie every entry to the file list's
/// `Weak` pointer so invalidation drops stale subsets automatically.
const MAX_GREP_REFINEMENT_ENTRIES: usize = 8;

struct GrepRefinementEntry {
    files: Weak<Vec<String>>,
    ignore_case: bool,
    query: String,
    matched_indices: Arc<Vec<usize>>,
}

#[derive(Default)]
struct GrepRefinement {
    recent: Vec<GrepRefinementEntry>,
}

impl GrepRefinement {
    fn lookup(
        &mut self,
        files: &Arc<Vec<String>>,
        query: &str,
        ignore_case: bool,
    ) -> Option<Arc<Vec<usize>>> {
        self.recent.retain(|e| e.files.strong_count() > 0);
        let needle = if ignore_case {
            query.to_lowercase()
        } else {
            query.to_string()
        };
        self.recent
            .iter()
            .filter(|e| {
                e.ignore_case == ignore_case
                    && Weak::ptr_eq(&e.files, &Arc::downgrade(files))
                    && !e.query.is_empty()
                    && needle.contains(&e.query)
            })
            .min_by_key(|e| e.matched_indices.len())
            .map(|e| Arc::clone(&e.matched_indices))
    }

    fn remember(
        &mut self,
        files: &Arc<Vec<String>>,
        query: &str,
        ignore_case: bool,
        mut matched_indices: Vec<usize>,
    ) {
        if query.is_empty() {
            return;
        }
        matched_indices.sort_unstable();
        let stored_query = if ignore_case {
            query.to_lowercase()
        } else {
            query.to_string()
        };
        let weak = Arc::downgrade(files);
        self.recent.retain(|e| {
            e.files.strong_count() > 0
                && !(e.ignore_case == ignore_case
                    && Weak::ptr_eq(&e.files, &weak)
                    && e.query == stored_query)
        });
        if self.recent.len() >= MAX_GREP_REFINEMENT_ENTRIES {
            self.recent.remove(0);
        }
        self.recent.push(GrepRefinementEntry {
            files: weak,
            ignore_case,
            query: stored_query,
            matched_indices: Arc::new(matched_indices),
        });
    }
}

fn grep_by_list(
    scan: &GrepScan,
    root_path: &std::path::Path,
    files: &[String],
    subset: Option<&[usize]>,
    collect_matched: bool,
    threads: usize,
    token: &CancellationToken,
) -> Option<Vec<usize>> {
    let count = subset.map_or(files.len(), <[usize]>::len);
    if count == 0 {
        return collect_matched.then(Vec::new);
    }
    let workers = worker_threads(threads).min(count).max(1);
    let chunk = count.div_ceil(workers).max(1);
    let matched = collect_matched.then(|| Mutex::new(Vec::<usize>::new()));
    std::thread::scope(|scope| {
        for start in (0..count).step_by(chunk) {
            let end = (start + chunk).min(count);
            let matched = matched.as_ref();
            scope.spawn(move || {
                let matcher = scan.matcher_for_worker();
                let mut searcher = new_searcher();
                let mut local_matched = Vec::new();
                for offset in start..end {
                    if !scan.running(token) {
                        return;
                    }
                    let idx = subset.map_or(offset, |s| s[offset]);
                    let rel = &files[idx];
                    if scan.visit(&mut searcher, &matcher, &root_path.join(rel), rel, token)
                        && collect_matched
                    {
                        local_matched.push(idx);
                    }
                }
                if let Some(m) = matched
                    && !local_matched.is_empty()
                {
                    m.lock()
                        .unwrap_or_else(|e| e.into_inner())
                        .extend(local_matched);
                }
            });
        }
    });
    matched.map(|m| m.into_inner().unwrap_or_else(|e| e.into_inner()))
}

/// Replay a ceiling-tripped query over the canonical path order.  The fast
/// parallel pass is intentionally retained for every ordinary query; only a
/// broad query reaches this single-worker path, which makes the exact prefix
/// covered by the ceiling independent of walk and worker scheduling.
fn grep_by_list_in_order(
    matcher: grep_regex::RegexMatcher,
    root_path: &std::path::Path,
    files: &[String],
    max_results: usize,
    ceiling: usize,
    extended_lines: bool,
    token: &CancellationToken,
) -> GrepOutcome {
    let scan = GrepScan::new(matcher, max_results, ceiling, extended_lines, None);
    let matcher = scan.matcher_for_worker();
    let mut searcher = new_searcher();
    for rel in files {
        if !scan.running(token) {
            break;
        }
        scan.visit(&mut searcher, &matcher, &root_path.join(rel), rel, token);
    }
    scan.finish(token, None)
}

fn new_searcher() -> grep_searcher::Searcher {
    SearcherBuilder::new()
        .line_terminator(grep_matcher::LineTerminator::crlf())
        .binary_detection(BinaryDetection::quit(b'\x00'))
        .build()
}

#[cfg(test)]
fn handle_grep_sync(
    root: &str,
    pattern: &str,
    options: GrepOptions,
    cached: Option<Arc<Vec<String>>>,
    stream: Option<GrepSink>,
    token: &CancellationToken,
) -> Result<GrepOutcome, String> {
    handle_grep_at(
        &validate_root(root)?,
        pattern,
        options,
        cached,
        None,
        stream,
        token,
    )
}

fn handle_grep_at(
    root_path: &Path,
    pattern: &str,
    options: GrepOptions,
    cached: Option<Arc<Vec<String>>>,
    refinement: Option<&Mutex<GrepRefinement>>,
    stream: Option<GrepSink>,
    token: &CancellationToken,
) -> Result<GrepOutcome, String> {
    let expression = if options.is_regex {
        pattern.to_string()
    } else {
        regex_syntax::escape(pattern)
    };
    let mut builder = grep_regex::RegexMatcherBuilder::new();
    builder
        .case_insensitive(options.ignore_case)
        .word(options.word_regexp)
        // Compile line anchors for both LF and CRLF. Guarantee that the
        // matcher cannot cross LF so grep can skip non-candidate lines.
        .multi_line(true)
        .crlf(true);
    let matcher = builder
        .build(&expression)
        .or_else(|error| match error.kind() {
            // An explicit LF (e.g. one branch of an alternation) still
            // works with the original line-at-a-time search strategy.
            grep_regex::ErrorKind::NotAllowed(_) => {
                builder.line_terminator(None).build(&expression)
            }
            _ => Err(error),
        })
        .map_err(|e| e.to_string())?;

    let max_results = options.max.max(1);
    let ceiling = max_results
        .saturating_mul(GREP_SCAN_CEILING_FACTOR)
        .max(GREP_SCAN_CEILING_MIN);
    let scan = GrepScan::new(
        matcher,
        max_results,
        ceiling,
        options.extended_lines,
        stream,
    );

    let mut walked = if let Some(files) = &cached {
        let can_refine = !options.is_regex && !options.word_regexp && !pattern.is_empty();
        let subset = if can_refine {
            refinement.and_then(|r| {
                r.lock()
                    .unwrap_or_else(|e| e.into_inner())
                    .lookup(files, pattern, options.ignore_case)
            })
        } else {
            None
        };
        let matched = grep_by_list(
            &scan,
            root_path,
            files,
            subset.as_deref().map(Vec::as_slice),
            can_refine && refinement.is_some(),
            options.threads,
            token,
        );
        if let (Some(matched), Some(refinement)) = (matched, refinement)
            && !scan.hit_ceiling()
            && !token.is_cancelled()
        {
            refinement
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .remember(files, pattern, options.ignore_case, matched);
        }
        None
    } else {
        let builder = WalkOptions {
            hidden: options.hidden,
            no_ignore: options.no_ignore,
            include_globs: &options.include_globs,
            exclude_globs: &options.exclude_globs,
            narrow_globs: &options.narrow_globs,
            threads: options.threads,
        }
        .builder(root_path)?;
        let files = walk_files(
            &builder,
            root_path,
            token,
            None,
            Some(&scan),
            options.file_cache,
        );
        if !options.file_cache && scan.hit_ceiling() && !token.is_cancelled() {
            // A cache opt-out only needs the candidate list for a broad
            // query. Reuse the compiled path filters on this second walk.
            walk_files(&builder, root_path, token, None, None, true)
        } else {
            files
        }
    };

    // Completion-order accounting is ideal for the common exact case, but
    // once the ceiling stops a parallel scan it makes the covered file set a
    // scheduling accident.  Replay only that rare case over the globally
    // sorted candidate list.  The replay is bounded by the same ceiling and
    // has no stream sink, so the final result deterministically replaces any
    // provisional batches from the fast pass.
    if scan.hit_ceiling() && !token.is_cancelled() {
        // With one cached chunk, the first pass itself followed the
        // canonical order. Reopening the files cannot improve the prefix.
        if let Some(files) = cached.as_ref()
            && (files.len() == 1 || worker_threads(options.threads) == 1)
        {
            return Ok(scan.finish(token, None));
        }
        // All three walk paths already sort before sharing their lists.
        // Borrow the canonical slice even for a warm, very large project.
        if let Some(files) = cached.as_deref().or(walked.as_ref()) {
            debug_assert!(files.is_sorted());
            return Ok(grep_by_list_in_order(
                scan.matcher_for_worker(),
                root_path,
                files,
                max_results,
                ceiling,
                options.extended_lines,
                token,
            ));
        }
    }

    // A ceiling-tripped walk may have completed its candidate list solely for
    // the replay above.  Never publish it as a cache entry for an inexact
    // request; exact walks preserve the existing cache-warming behaviour.
    if scan.hit_ceiling() {
        walked = None;
    }

    Ok(scan.finish(token, walked))
}

// ─────────────────── stdout writer ───────────────────

async fn send_event(tx: &EventTx, evt: &Event) {
    if tx.is_stalled() {
        return;
    }
    if let Ok(line) = serde_json::to_string(evt) {
        let _ = tx.send(line).await;
    }
}

// Reserve outside the cache lock. Then check the generation and enqueue
// synchronously under it, so an old result cannot cross an invalidation ACK.
async fn send_search_event(
    tx: &EventTx,
    event: &Event,
    cache: &FileCache,
    root: &TrackedRoot,
    token: &CancellationToken,
) {
    if tx.is_stalled() || !root.epoch.is_current() || token.is_cancelled() {
        return;
    }
    let Ok(line) = serde_json::to_string(event) else {
        return;
    };
    let permit = tx.reserve().await;
    let _state = cache.read().await;
    if !root.epoch.is_current() || token.is_cancelled() {
        return;
    }
    if let Ok(permit) = permit {
        permit.send(line);
    }
}

/// A request may contain 256 path globs of 4096 raw bytes each. JSON can expand
/// every control byte to six ASCII bytes (`\u00xx`), so the glob fields alone
/// can legitimately exceed six MiB. Eight MiB admits that documented field
/// maximum plus request metadata while still bounding an unterminated line.
const MAX_REQUEST_LINE_BYTES: usize = 8 * 1024 * 1024;

// ─────────────────── Main ───────────────────

const USAGE: &str = "\
Usage: jvide-daemon simplefinder [OPTION]

With no arguments the daemon serves newline-delimited JSON requests on stdin
and writes replies to stdout.  This mode is useful for testing a single service.

Options:
  -V, --version    print the version and exit
  -h, --help       print this help and exit
      --self-test  run one request through the daemon in-process and exit
";

/// Drives a real request through [`serve`] over in-memory pipes.
///
/// The installer needs to know that the binary it just built actually works,
/// and a version string only proves the file is not corrupt.  This exercises
/// the parse -> dispatch -> reply path that every request takes.  It used to
/// build its own `Event::Pong` and then check that against the constant it had
/// just put in it, which is a serde round-trip test wearing an installer gate's
/// name: the ping handler could have announced any protocol at all and this
/// still printed `ok`.
async fn self_test() -> Result<(), String> {
    use tokio::io::AsyncReadExt;

    let request = format!("{}\n", serde_json::json!({"id": 1, "type": "ping"}));

    // `run` spawns its writer task, so the sink has to be owned and 'static --
    // a borrowed Vec will not do.  A duplex pipe gives an owned write half;
    // run drops it on the way out, which is what ends the read below.
    let (mut client, server) = tokio::io::duplex(64 * 1024);
    serve(request.as_bytes(), server)
        .await
        .map_err(|error| format!("daemon loop failed: {error}"))?;

    let mut reply = String::new();
    client
        .read_to_string(&mut reply)
        .await
        .map_err(|error| format!("could not read the reply: {error}"))?;
    let first = reply
        .lines()
        .next()
        .ok_or_else(|| "daemon produced no reply".to_string())?;
    let parsed: serde_json::Value =
        serde_json::from_str(first).map_err(|error| format!("reply was not JSON: {error}"))?;

    match parsed
        .get("protocol_version")
        .and_then(serde_json::Value::as_u64)
    {
        Some(version) if version == u64::from(PROTOCOL_VERSION) => Ok(()),
        Some(version) => Err(format!(
            "daemon announced protocol {version}, this build is {PROTOCOL_VERSION}"
        )),
        None => Err(format!("reply carried no protocol version: {first}")),
    }
}

pub fn cli() -> std::process::ExitCode {
    jvide_io::run_cli(run_cli())
}

async fn run_cli() -> std::process::ExitCode {
    let args: Vec<String> = std::env::args().skip(2).collect();
    match args.first().map(String::as_str) {
        None => match serve(tokio::io::stdin(), tokio::io::stdout()).await {
            Ok(()) => std::process::ExitCode::SUCCESS,
            Err(error) => {
                eprintln!("simplefinder-daemon: {error}");
                std::process::ExitCode::FAILURE
            }
        },
        Some("--version" | "-V") => {
            println!("simplefinder-daemon {}", env!("CARGO_PKG_VERSION"));
            std::process::ExitCode::SUCCESS
        }
        Some("--help" | "-h") => {
            println!(
                "simplefinder-daemon {}\n\n{USAGE}",
                env!("CARGO_PKG_VERSION")
            );
            std::process::ExitCode::SUCCESS
        }
        Some("--self-test") => match self_test().await {
            Ok(()) => {
                println!("ok");
                std::process::ExitCode::SUCCESS
            }
            Err(message) => {
                eprintln!("self-test failed: {message}");
                std::process::ExitCode::FAILURE
            }
        },
        Some(other) => {
            eprintln!("unknown argument: {other}\n\n{USAGE}");
            std::process::ExitCode::from(2)
        }
    }
}

type CancelMap = Arc<RwLock<HashMap<u64, Arc<CancellationToken>>>>;

/// Register one live request. Reusing an id supersedes and cancels its former
/// owner; the old worker may still be unwinding, so retirement below must use
/// identity rather than blindly removing whichever token now owns the id.
async fn register_request(cancels: &CancelMap, id: u64) -> Arc<CancellationToken> {
    let token = Arc::new(CancellationToken::new());
    if let Some(previous) = cancels.write().await.insert(id, token.clone()) {
        previous.cancel();
    }
    token
}

async fn cancel_request(cancels: &CancelMap, id: u64) {
    if let Some(token) = cancels.read().await.get(&id) {
        token.cancel();
    }
}

async fn retire_request(cancels: &CancelMap, id: u64, token: &Arc<CancellationToken>) {
    let mut map = cancels.write().await;
    if map
        .get(&id)
        .is_some_and(|current| Arc::ptr_eq(current, token))
    {
        map.remove(&id);
    }
}

async fn process_requests<R>(input: R, out_tx: EventTx) -> std::io::Result<()>
where
    R: AsyncRead + Unpin,
{
    let mut input = BufReader::new(input);

    let mut request_tasks = tokio::task::JoinSet::new();

    let cancels: CancelMap = Arc::new(RwLock::new(HashMap::new()));

    let file_cache: FileCache = Arc::new(RwLock::new(CacheState::default()));
    let refinement = Arc::new(Mutex::new(FileRefinement::default()));
    let grep_refinement = Arc::new(Mutex::new(GrepRefinement::default()));

    loop {
        if out_tx.is_stalled() {
            break;
        }
        let line = tokio::select! {
            biased;
            () = out_tx.wait_stalled() => break,
            line = read_request_line(&mut input, MAX_REQUEST_LINE_BYTES) => {
                let Some(line) = line? else {
                    break;
                };
                line
            }
        };
        while let Some(result) = request_tasks.try_join_next() {
            if let Err(error) = result {
                eprintln!("simplefinder-daemon: request task failed: {error}");
            }
        }
        let line = match line {
            Ok(line) => line,
            Err(message) => {
                send_event(&out_tx, &Event::Error { id: 0, message }).await;
                continue;
            }
        };
        if line.trim().is_empty() {
            continue;
        }
        let req = match serde_json::from_str::<Request>(&line) {
            Ok(r) => r,
            Err(e) => {
                send_event(
                    &out_tx,
                    &Event::Error {
                        id: 0,
                        message: format!("invalid request: {e}"),
                    },
                )
                .await;
                continue;
            }
        };

        match req {
            Request::Ping { id } => {
                send_event(
                    &out_tx,
                    &Event::Pong {
                        id,
                        protocol_version: PROTOCOL_VERSION,
                        version: env!("CARGO_PKG_VERSION"),
                        capabilities: capabilities(),
                    },
                )
                .await;
            }
            Request::InvalidateFiles { id, paths } => match mutation_paths(&paths) {
                Ok(paths) => {
                    invalidate_file_cache(&file_cache, &paths).await;
                    send_event(&out_tx, &Event::FilesInvalidated { id }).await;
                }
                Err(message) => {
                    send_event(
                        &out_tx,
                        &Event::Error {
                            id,
                            message: message.into(),
                        },
                    )
                    .await
                }
            },
            Request::Cancel { id } => {
                cancel_request(&cancels, id).await;
            }
            Request::Files {
                id,
                root,
                query,
                max,
                hidden,
                no_ignore,
                include_globs,
                exclude_globs,
                narrow_globs,
                threads,
            } => {
                let tx = out_tx.clone();
                let refinement = Arc::clone(&refinement);
                let cancels = cancels.clone();
                let cache = file_cache.clone();
                let token = register_request(&cancels, id).await;

                request_tasks.spawn(async move {
                    let started = Instant::now();
                    let root = match begin_file_search(&cache, &root).await {
                        Ok(root) => root,
                        Err(message) => {
                            send_event(&tx, &Event::Error { id, message }).await;
                            retire_request(&cancels, id, &token).await;
                            return;
                        }
                    };
                    let files = match get_or_walk_files(
                        &cache,
                        &root,
                        &WalkOptions {
                            hidden,
                            no_ignore,
                            include_globs: &include_globs,
                            exclude_globs: &exclude_globs,
                            narrow_globs: &narrow_globs,
                            threads,
                        },
                        &token,
                    )
                    .await
                    {
                        Ok(Some(f)) => f,
                        Ok(None) => {
                            // Cancelled during walk
                            retire_request(&cancels, id, &token).await;
                            return;
                        }
                        Err(message) => {
                            send_search_event(
                                &tx,
                                &Event::Error { id, message },
                                &cache,
                                &root,
                                &token,
                            )
                            .await;
                            retire_request(&cancels, id, &token).await;
                            return;
                        }
                    };

                    if token.is_cancelled() {
                        retire_request(&cancels, id, &token).await;
                        return;
                    }

                    let max = max.min(5_000);
                    let token_clone = token.clone();
                    let result = tokio::task::spawn_blocking(move || {
                        fuzzy_filter(&files, &query, max, threads, &token_clone, &refinement)
                    })
                    .await;
                    let (items, total) = match result {
                        Ok(Some(result)) => result,
                        Ok(None) => {
                            retire_request(&cancels, id, &token).await;
                            return;
                        }
                        Err(e) => {
                            send_search_event(
                                &tx,
                                &Event::Error {
                                    id,
                                    message: format!("fuzzy match failed: {e}"),
                                },
                                &cache,
                                &root,
                                &token,
                            )
                            .await;
                            retire_request(&cancels, id, &token).await;
                            return;
                        }
                    };
                    if token.is_cancelled() {
                        retire_request(&cancels, id, &token).await;
                        return;
                    }
                    let capped = total > items.len();
                    send_search_event(
                        &tx,
                        &Event::FilesResult {
                            id,
                            items,
                            done: true,
                            total,
                            capped,
                            elapsed_ms: started.elapsed().as_millis(),
                        },
                        &cache,
                        &root,
                        &token,
                    )
                    .await;

                    retire_request(&cancels, id, &token).await;
                });
            }
            Request::Grep {
                id,
                root,
                pattern,
                regex,
                word_regexp,
                ignore_case,
                max,
                hidden,
                no_ignore,
                include_globs,
                exclude_globs,
                narrow_globs,
                stream,
                file_cache: use_file_cache,
                extended_lines,
                threads,
            } => {
                let tx = out_tx.clone();
                let cancels = cancels.clone();
                let cache = file_cache.clone();
                let grep_ref = grep_refinement.clone();
                let token = register_request(&cancels, id).await;

                request_tasks.spawn(async move {
                    let started = Instant::now();
                    let root = match begin_file_search(&cache, &root).await {
                        Ok(root) => root,
                        Err(message) => {
                            send_event(&tx, &Event::Error { id, message }).await;
                            retire_request(&cancels, id, &token).await;
                            return;
                        }
                    };
                    let token_clone = token.clone();
                    let max = max.min(5_000);
                    // Partial batches are best-effort: each one supersedes the
                    // last, so `try_send` may drop one when Vim is behind
                    // without losing anything.  Only the final `done: true`
                    // reply below is sent with backpressure, because it is the
                    // one the panel is not allowed to miss.
                    let sink: Option<GrepSink> = stream.then(|| {
                        let tx = tx.clone();
                        let stream_token = token.clone();
                        let stream_epoch = root.epoch.clone();
                        let stream_cache = cache.clone();
                        Arc::new(
                            move |items: Vec<GrepItem>, total: usize, total_exact: bool| {
                                let event = Event::GrepResult {
                                    id,
                                    done: false,
                                    total,
                                    capped: total > items.len(),
                                    total_exact,
                                    elapsed_ms: started.elapsed().as_millis(),
                                    items,
                                };
                                if let Ok(line) = serde_json::to_string(&event)
                                    && let Ok(_state) = stream_cache.try_read()
                                    && stream_epoch.is_current()
                                    && !stream_token.is_cancelled()
                                {
                                    let _ = tx.try_send(line);
                                }
                            },
                        ) as GrepSink
                    });
                    // Interactive grep sends one request per keystroke and each
                    // used to re-walk the tree before reading a single file.
                    // The walk options are the file finder's, so a warm entry
                    // here is the same list a `files` request would serve.
                    let walk_options = WalkOptions {
                        hidden,
                        no_ignore,
                        include_globs: &include_globs,
                        exclude_globs: &exclude_globs,
                        narrow_globs: &narrow_globs,
                        threads,
                    };
                    // Keep the key across the scan so publishing needs no
                    // extra copy of the glob lists or second serialization.
                    let cache_key = if use_file_cache {
                        walk_cache_key(&root.path, &walk_options).ok()
                    } else {
                        None
                    };
                    let cached = match &cache_key {
                        Some(key) => cached_files(&cache, &root, key).await,
                        None => None,
                    };
                    let grep_root = root.path.clone();
                    let result = tokio::task::spawn_blocking(move || {
                        handle_grep_at(
                            &grep_root,
                            &pattern,
                            GrepOptions {
                                is_regex: regex,
                                word_regexp,
                                ignore_case,
                                max,
                                hidden,
                                no_ignore,
                                include_globs,
                                exclude_globs,
                                narrow_globs,
                                file_cache: use_file_cache,
                                extended_lines,
                                threads,
                            },
                            cached,
                            Some(&grep_ref),
                            sink,
                            &token_clone,
                        )
                    })
                    .await;

                    if token.is_cancelled() {
                        retire_request(&cancels, id, &token).await;
                        return;
                    }

                    match result {
                        Ok(Ok(mut outcome)) => {
                            // A grep that had to walk has produced exactly the
                            // list the file finder walks for, so publish it and
                            // spare the next keystroke its own walk.  `walked`
                            // is None unless this request asked for the shared
                            // cache and the walk ran to completion.
                            if let (Some(walked), Some(key)) = (outcome.walked.take(), cache_key) {
                                publish_files(&cache, &root, key, Arc::new(walked), &token).await;
                            }
                            let capped = outcome.total > outcome.items.len();
                            send_search_event(
                                &tx,
                                &Event::GrepResult {
                                    id,
                                    items: outcome.items,
                                    done: true,
                                    total: outcome.total,
                                    capped,
                                    total_exact: outcome.total_exact,
                                    elapsed_ms: started.elapsed().as_millis(),
                                },
                                &cache,
                                &root,
                                &token,
                            )
                            .await;
                        }
                        Ok(Err(msg)) => {
                            send_search_event(
                                &tx,
                                &Event::Error { id, message: msg },
                                &cache,
                                &root,
                                &token,
                            )
                            .await;
                        }
                        Err(e) => {
                            send_search_event(
                                &tx,
                                &Event::Error {
                                    id,
                                    message: format!("task failed: {e}"),
                                },
                                &cache,
                                &root,
                                &token,
                            )
                            .await;
                        }
                    }

                    retire_request(&cancels, id, &token).await;
                });
            }
        }
    }

    // Closing stdin means no more requests, not that replies already accepted
    // may be discarded.  Drain them, but keep shutdown bounded: a wedged
    // filesystem worker or a client that stopped reading stdout must not keep
    // a piped daemon alive forever.
    let drained = tokio::time::timeout(std::time::Duration::from_secs(5), async {
        while let Some(result) = request_tasks.join_next().await {
            if let Err(error) = result {
                eprintln!("simplefinder-daemon: request task failed during drain: {error}");
            }
        }
    })
    .await;
    if drained.is_err() {
        for token in cancels.read().await.values() {
            token.cancel();
        }
        request_tasks.abort_all();
        while request_tasks.join_next().await.is_some() {}
    }
    drop(out_tx);
    Ok(())
}

/// Handle a single logical JVide session over any pair of streams.
pub async fn serve<R, W>(input: R, output: W) -> std::io::Result<()>
where
    R: AsyncRead + Unpin,
    W: AsyncWrite + Unpin + Send + 'static,
{
    let (sender, out_rx) = tokio::sync::mpsc::channel::<String>(4096);
    let out_tx = EventTx::new(sender);
    let writer = EventWriter::start(output, out_rx);
    let result = process_requests(input, out_tx).await;
    let written = writer.finish().await;
    result?;
    written
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{fs, time::SystemTime};
    use tokio::io::AsyncWriteExt;

    /// `--self-test` used to build its own `Event::Pong` from
    /// `PROTOCOL_VERSION` and then assert the result carried
    /// `PROTOCOL_VERSION`, so its mismatch arm was unreachable and the real
    /// ping handler -- a second, separate `Event::Pong` -- was never touched.
    /// Change that handler to announce anything but this build's protocol and
    /// this fails, which is the whole point of the gate.
    #[tokio::test]
    async fn self_test_drives_the_real_ping_handler() {
        self_test()
            .await
            .expect("--self-test must pass on a coherent build");
    }

    #[tokio::test]
    async fn ping_handler_announces_this_builds_protocol() {
        use tokio::io::AsyncReadExt;

        let (mut request_writer, request_reader) = tokio::io::duplex(4096);
        let (response_writer, mut response_reader) = tokio::io::duplex(64 * 1024);
        let runner = tokio::spawn(serve(request_reader, response_writer));

        request_writer
            .write_all(b"{\"type\":\"ping\",\"id\":11}\n")
            .await
            .unwrap();
        request_writer.shutdown().await.unwrap();

        let mut response = String::new();
        response_reader.read_to_string(&mut response).await.unwrap();
        runner.await.unwrap().unwrap();

        let event: serde_json::Value = serde_json::from_str(response.trim()).unwrap();
        assert_eq!(event["type"], "pong");
        assert_eq!(event["id"], 11);
        assert_eq!(
            event["protocol_version"],
            serde_json::json!(u64::from(PROTOCOL_VERSION)),
            "the handshake the Vim side gates its features on"
        );
        assert_eq!(event["version"], env!("CARGO_PKG_VERSION"));
        assert_eq!(event["capabilities"]["extended_lines"], true);
        assert_eq!(event["capabilities"]["word_regexp"], true);
        assert_eq!(event["capabilities"]["narrow_globs"], true);
    }

    #[tokio::test]
    async fn reused_request_id_keeps_the_new_cancel_owner() {
        let cancels: CancelMap = Arc::new(RwLock::new(HashMap::new()));
        let first = register_request(&cancels, 7).await;
        let second = register_request(&cancels, 7).await;

        assert!(
            first.is_cancelled(),
            "a reused id supersedes the old worker"
        );
        assert!(!second.is_cancelled());

        // The old worker commonly reaches its cleanup after the replacement
        // was registered. It must not remove the replacement's token.
        retire_request(&cancels, 7, &first).await;
        assert!(
            cancels
                .read()
                .await
                .get(&7)
                .is_some_and(|current| Arc::ptr_eq(current, &second))
        );

        cancel_request(&cancels, 7).await;
        assert!(second.is_cancelled());
        retire_request(&cancels, 7, &second).await;
        assert!(cancels.read().await.is_empty());
    }

    #[tokio::test]
    async fn bounded_request_reader_recovers_at_the_next_record() {
        let input = b"0123456789\n{\"type\":\"ping\",\"id\":7}\r\n";
        let mut reader = BufReader::new(&input[..]);

        let oversized = read_request_line(&mut reader, 8)
            .await
            .unwrap()
            .unwrap()
            .unwrap_err();
        assert_eq!(oversized, "request line exceeds 8 bytes");

        let next = read_request_line(&mut reader, 64)
            .await
            .unwrap()
            .unwrap()
            .unwrap();
        assert_eq!(next, r#"{"type":"ping","id":7}"#);
        assert!(read_request_line(&mut reader, 64).await.unwrap().is_none());

        let mut exact_crlf = BufReader::new(&b"12345678\r\n"[..]);
        assert_eq!(
            read_request_line(&mut exact_crlf, 8)
                .await
                .unwrap()
                .unwrap()
                .unwrap(),
            "12345678"
        );
    }

    #[tokio::test]
    async fn request_reader_admits_worst_case_escaped_path_globs() {
        let glob = "\u{1}".repeat(MAX_PATH_GLOB_BYTES);
        let line = serde_json::to_string(&serde_json::json!({
            "type": "files",
            "id": 9,
            "root": "/tmp",
            "include_globs": vec![glob; MAX_PATH_GLOBS],
        }))
        .unwrap();
        assert!(line.len() > 4 * 1024 * 1024);
        assert!(line.len() <= MAX_REQUEST_LINE_BYTES);

        let mut input = line.into_bytes();
        input.push(b'\n');
        let mut reader = BufReader::new(input.as_slice());
        assert!(
            read_request_line(&mut reader, MAX_REQUEST_LINE_BYTES)
                .await
                .unwrap()
                .unwrap()
                .is_ok()
        );
    }

    fn temp_project() -> PathBuf {
        let unique = SystemTime::now()
            .duration_since(SystemTime::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let path = std::env::temp_dir().join(format!("simplefinder-test-{unique}"));
        fs::create_dir_all(&path).unwrap();
        path
    }

    /// Scoring is split across threads, so the merge has to reproduce exactly
    /// what one thread would have produced: same survivors, same order, same
    /// total, same highlight positions.  A chunk boundary in the wrong place,
    /// or a merge that lets thread completion order leak into the ranking,
    /// shows up here as a different list.
    #[test]
    fn parallel_scoring_ranks_exactly_as_one_thread_would() {
        // Comfortably more candidates than FUZZY_CHUNK_MIN, so the parallel
        // path actually splits, with scores that genuinely differ: the query
        // matches contiguously in some paths and scattered in others.
        let mut files: Vec<String> = (0..9_000)
            .map(|n| format!("crates/pkg{n:04}/src/needle_target.rs"))
            .collect();
        files.extend((0..3_000).map(|n| format!("vendor/n{n:04}/e/e/d/l/e/other.rs")));
        files.extend((0..2_000).map(|n| format!("docs/unrelated{n:04}.md")));
        files.sort();
        let files = Arc::new(files);

        let token = CancellationToken::new();
        let (single, single_total) =
            fuzzy_filter(&files, "needle", 200, 1, &token, &Mutex::default()).unwrap();
        for threads in [2, 4, 13] {
            let (many, total) =
                fuzzy_filter(&files, "needle", 200, threads, &token, &Mutex::default()).unwrap();
            assert_eq!(total, single_total, "{threads} threads changed the total");
            assert_eq!(
                many.iter().map(|i| &i.path).collect::<Vec<_>>(),
                single.iter().map(|i| &i.path).collect::<Vec<_>>(),
                "{threads} threads changed the ranking"
            );
            assert_eq!(
                many.iter().map(|i| &i.indices).collect::<Vec<_>>(),
                single.iter().map(|i| &i.indices).collect::<Vec<_>>(),
                "{threads} threads changed the highlight positions"
            );
        }
        assert_eq!(single.len(), 200, "the cap still applies");
    }

    /// An explicit thread count is honoured, and a nonsensical one cannot turn
    /// into thousands of threads or none at all.
    #[test]
    fn worker_threads_are_clamped() {
        assert_eq!(worker_threads(1), 1);
        assert_eq!(worker_threads(7), 7);
        assert_eq!(worker_threads(usize::MAX), 64);
        assert!(worker_threads(0) >= 1);
    }

    #[test]
    fn typing_rescores_all_prior_hits_even_beyond_the_visible_page() {
        let mut paths: Vec<_> = (0..18_000)
            .map(|i| match i % 6 {
                0 => format!("src/pkG/{i}/abc.rs"),
                1 => format!("文档/p-k-g/{i}/aZ.txt"),
                _ => format!("docs/paper-{i}.txt"),
            })
            .collect();
        paths.push("pkgaZ".into());
        let files = Arc::new(paths);
        let token = CancellationToken::new();
        let cache = Mutex::default();
        let run = |query, max, threads, cache: &Mutex<_>| {
            fuzzy_filter(&files, query, max, threads, &token, cache).unwrap()
        };
        let (_, total) = run("p", 1, 4, &cache);
        assert_eq!(total, files.len());
        assert!(
            cache
                .lock()
                .unwrap()
                .lookup(&files, "pk", 1, true)
                .is_none()
        );
        let (_, total) = run("pkg", 1, 4, &cache);
        assert_eq!(total, 6001);
        assert_eq!(
            cache
                .lock()
                .unwrap()
                .lookup(&files, "pkga", 1, true)
                .unwrap()
                .hits
                .as_ref()
                .unwrap()
                .len(),
            total
        );
        // Compare score, order, highlights and count with a full serial scan.
        for query in ["pkga", "pkgaZ", "pkg", "pkg$", "!abc", "!abcd", "文档", ""] {
            let warm = run(query, 17, 4, &cache);
            let cold = run(query, 17, 1, &Mutex::default());
            assert_eq!(
                serde_json::to_vec(&warm).unwrap(),
                serde_json::to_vec(&cold).unwrap(),
                "{query}"
            );
        }
    }

    #[test]
    fn refinements_are_scoped_to_one_walk_and_never_pin_it() {
        let files = Arc::new(vec!["old".to_owned(); FUZZY_CHUNK_MIN]);
        let token = CancellationToken::new();
        let cache = Mutex::default();
        let (_, total) = fuzzy_filter(&files, "new", 20, 4, &token, &cache).unwrap();
        assert_eq!(total, 0);
        let next = cache
            .lock()
            .unwrap()
            .lookup(&files, "newer", 1, true)
            .unwrap();
        assert!(next.hits.as_ref().unwrap().is_empty());
        drop(files);
        assert!(next.files.upgrade().is_none());

        let fresh = Arc::new(vec!["newer".to_owned(); FUZZY_CHUNK_MIN]);
        assert!(
            cache
                .lock()
                .unwrap()
                .lookup(&fresh, "newer", 1, true)
                .is_none()
        );
        let (_, total) = fuzzy_filter(&fresh, "newer", 0, 1, &token, &cache).unwrap();
        assert_eq!(total, fresh.len());
        token.cancel();
        assert!(fuzzy_filter(&fresh, "newest", 3, 1, &token, &cache).is_none());
        let state = cache.lock().unwrap();
        assert_eq!(state.recent.len(), 1);
        assert_eq!(state.recent[0].query.as_ref(), "newer");
    }

    #[test]
    fn repeated_queries_replay_exact_ranked_pages_including_unicode_and_operators() {
        let files = Arc::new(
            (0..MAX_REFINEMENT_HITS + 1)
                .map(|i| format!("src/{i}/文档.rs"))
                .collect::<Vec<_>>(),
        );
        let token = CancellationToken::new();
        let cache = Mutex::default();
        let run = |query, max| fuzzy_filter(&files, query, max, 4, &token, &cache).unwrap();
        let recent = || Arc::clone(cache.lock().unwrap().recent.last().unwrap());
        for query in ["src", "'文档", "!missing"] {
            let (items, total) = run(query, 17);
            let saved = recent();
            assert!(saved.hits.is_none());
            assert_eq!(total, files.len());
            run("src1", 1);
            let (back, count) = run(query, 9);
            assert!(
                Arc::ptr_eq(&saved, &recent()),
                "expected replay for {query}"
            );
            assert_eq!(count, total);
            assert_eq!(
                serde_json::to_vec(&back).unwrap(),
                serde_json::to_vec(&items[..9]).unwrap()
            );
            let (more, count) = run(query, 23);
            assert_eq!(count, total);
            assert_eq!(more.len(), 23);
            assert!(
                !Arc::ptr_eq(&saved, &recent()),
                "larger page must rank again"
            );
            assert_eq!(
                serde_json::to_vec(&more[..17]).unwrap(),
                serde_json::to_vec(&items).unwrap()
            );
        }
    }

    #[test]
    fn edits_choose_the_narrowest_complete_subsequence_without_relaxing_case() {
        let mut paths: Vec<_> = (0..4_000).map(|i| format!("alpha/file{i}.rs")).collect();
        paths.extend(["alpha/zebra.rs", "aZb", "A-z-b", "azb"].map(String::from));
        let files = Arc::new(paths);
        let token = CancellationToken::new();
        let cache = Mutex::default();
        let run = |query| fuzzy_filter(&files, query, 2, 2, &token, &cache).unwrap();
        run("ab");
        run("a");
        run("e");
        run("other");
        let prior = cache
            .lock()
            .unwrap()
            .lookup(&files, "aZb", 2, true)
            .unwrap();
        assert_eq!(prior.query.as_ref(), "ab");
        assert_eq!(prior.hits.as_ref().unwrap().len(), 4);
        assert_eq!(run("aZb").1, 1);
        for query in ["azb", "A-z-b", "ab", "ab$", "a!b", "a文b", "a b", ""] {
            let full = fuzzy_filter(&files, query, 2, 1, &token, &Mutex::default()).unwrap();
            assert_eq!(
                serde_json::to_vec(&run(query)).unwrap(),
                serde_json::to_vec(&full).unwrap(),
                "{query}"
            );
        }
    }

    #[test]
    fn refinement_limits_ranked_bytes_and_evicts_the_least_recent_query() {
        let files = Arc::new(vec!["xy".to_owned(); 5_000]);
        let token = CancellationToken::new();
        let cache = Mutex::default();
        let run = |query: &str, max| fuzzy_filter(&files, query, max, 2, &token, &cache).unwrap();
        let (all, total) = run("xy", 5_000);
        let saved = Arc::clone(cache.lock().unwrap().recent.last().unwrap());
        assert_eq!(all.len(), total);
        assert!(saved.rows.len() < total);
        assert_eq!(saved.hits.as_ref().unwrap().len(), total);
        assert!(size_of_val(&*saved.rows) + size_of_val(&*saved.highlights) <= MAX_REFINEMENT_PAGE);
        assert_eq!(
            run("xy", saved.rows.len() + 1).0.len(),
            saved.rows.len() + 1
        );
        for i in 1..MAX_REFINEMENTS {
            run(&format!("missing{i}"), 1);
        }
        run("xy", 1);
        run("new", 1);
        run(&"x".repeat(MAX_REFINEMENT_QUERY + 1), 1);
        let state = cache.lock().unwrap();
        assert_eq!(state.recent.len(), MAX_REFINEMENTS);
        assert!(state.recent.iter().any(|q| q.query.as_ref() == "xy"));
        assert!(!state.recent.iter().any(|q| q.query.as_ref() == "missing1"));
        assert_eq!(state.recent.last().unwrap().query.as_ref(), "new");
    }

    #[test]
    fn literal_path_outranks_fuzzy_operators_before_truncation() {
        let query = "目录:1/中 文 !ignore.rs";
        let mut files: Vec<String> = (0..5_000).map(|n| format!("目录:1/中 文{n}.rs")).collect();
        files.push(query.to_owned());
        let files = Arc::new(files);
        for threads in [1, 4] {
            let token = CancellationToken::new();
            let (items, total) =
                fuzzy_filter(&files, query, 1, threads, &token, &Mutex::default()).unwrap();
            assert_eq!(total, files.len());
            assert_eq!(items.len(), 1);
            assert_eq!(items[0].path, query);
            assert_eq!(
                items[0].indices,
                (0..query.chars().count()).collect::<Vec<_>>()
            );
        }
    }

    #[test]
    fn fuzzy_filter_is_ranked_and_deterministic() {
        let files = Arc::new(vec![
            "src/simple_finder.rs".to_string(),
            "docs/finder.md".to_string(),
            "src/other.rs".to_string(),
        ]);
        let token = CancellationToken::new();
        let (items, total) =
            fuzzy_filter(&files, "finder", 10, 0, &token, &Mutex::default()).unwrap();

        assert_eq!(total, 2);
        assert_eq!(items.len(), 2);
        assert!(items[0].score >= items[1].score);
        assert!(items.iter().all(|item| item.path.contains("finder")));
        // Highlight indices point at the matched chars in each path.
        for item in &items {
            assert!(!item.indices.is_empty());
            let chars: Vec<char> = item.path.chars().collect();
            let matched: String = item.indices.iter().map(|&i| chars[i]).collect();
            assert_eq!(matched.to_lowercase(), "finder");
        }
    }

    #[test]
    fn path_text_preserves_graphemes_at_ascii_boundaries() {
        let mut buf = Vec::new();
        let ascii = "src/\r\n/finder.rs";
        assert_eq!(
            path_text(ascii, &mut buf),
            Utf32Str::Ascii(ascii.as_bytes())
        );

        // A Unicode span can start or end in the middle of a grapheme.
        // Compare with segmenting the entire path, including CRLF in
        // otherwise ASCII directories and filenames.
        for prefix in ["", "a", "src/cafe", "src/\r\n/lib/"] {
            for middle in [
                "中",
                "\u{301}",
                "\u{600}",
                "\u{301}目录/👩\u{200d}💻/\u{600}",
                "🇯🇵/café",
            ] {
                for suffix in ["", "z", "abc.rs", "lib/\r\n/name.rs"] {
                    let path = format!("{prefix}{middle}{suffix}");
                    let expected = nucleo_matcher::chars::graphemes(&path).collect::<Vec<_>>();
                    assert_eq!(
                        path_text(&path, &mut buf),
                        Utf32Str::Unicode(&expected),
                        "{path:?}"
                    );
                }
            }
        }
    }

    #[test]
    fn decomposed_accents_do_not_shift_matching_or_highlights() {
        let files = Arc::new(vec![
            "cafe\u{301}-finder.rs".into(),
            "café-finder.rs".into(),
        ]);
        let token = CancellationToken::new();
        let (items, total) =
            fuzzy_filter(&files, "'e-finder", 10, 1, &token, &Mutex::default()).unwrap();
        assert_eq!(total, 2);
        for item in items {
            assert_eq!(item.indices, (3..11).collect::<Vec<_>>(), "{}", item.path);
        }
        let (exact, _) = fuzzy_filter(&files, &files[0], 1, 1, &token, &Mutex::default()).unwrap();
        assert_eq!(exact[0].path, files[0]);
        assert_eq!(exact[0].indices, (0..14).collect::<Vec<_>>());
    }

    #[test]
    fn bounded_pages_match_a_complete_ranking_even_with_late_ties() {
        let mut files: Vec<String> = (0..8_100)
            .rev()
            .map(|n| match n % 3 {
                0 => format!("lib/{n:05}/ab.rs"),
                1 => format!("src/{n:05}/a___b.rs"),
                _ => format!("docs/{n:05}/readme.txt"),
            })
            .collect();
        files.push("ab".into());
        let files = Arc::new(files);
        let token = CancellationToken::new();
        let (all, total) =
            fuzzy_filter(&files, "ab", files.len(), 1, &token, &Mutex::default()).unwrap();
        assert_eq!(total, 5_401);
        assert_eq!(all[0].path, "ab");
        assert!(all.windows(2).all(|two| two[0].score > two[1].score
            || (two[0].score == two[1].score && two[0].path < two[1].path)));
        for max in [0, 1, 17, 200, 5_000] {
            for threads in [1, 4] {
                let (page, count) =
                    fuzzy_filter(&files, "ab", max, threads, &token, &Mutex::default()).unwrap();
                assert_eq!(count, total);
                assert_eq!(
                    serde_json::to_string(&page).unwrap(),
                    serde_json::to_string(&all[..max]).unwrap()
                );
            }
        }
        token.cancel();
        for query in ["", "ab"] {
            assert!(fuzzy_filter(&files, query, 1, 4, &token, &Mutex::default()).is_none());
        }
    }

    #[test]
    fn fuzzy_filter_reports_total_before_truncation() {
        let files = Arc::new(vec!["a.rs".into(), "ab.rs".into(), "abc.rs".into()]);
        let (items, total) = fuzzy_filter(
            &files,
            "a",
            1,
            0,
            &CancellationToken::new(),
            &Mutex::default(),
        )
        .unwrap();

        assert_eq!(items.len(), 1);
        assert_eq!(total, 3);
    }

    #[test]
    fn grep_stops_between_reads_without_matching_an_incomplete_line() {
        // Simulate a stop while the first block is in flight. No complete
        // line has reached the sink, so it cannot stop the search itself.
        struct FirstBlock<'a>(&'a dyn Fn());
        impl io::Read for FirstBlock<'_> {
            fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
                (self.0)();
                (&b"partial"[..]).read(buf)
            }
        }

        for reached_ceiling in [false, true] {
            let scan = GrepScan::new(
                grep_regex::RegexMatcher::new("partial$").unwrap(),
                1,
                10,
                false,
                None,
            );
            let token = CancellationToken::new();
            let stop = || {
                assert!(scan.running(&token), "read again after the scan stopped");
                if reached_ceiling {
                    scan.ceiling_hit.store(true, Ordering::Relaxed);
                } else {
                    token.cancel();
                }
            };
            let reader = GrepReader {
                inner: FirstBlock(&stop),
                scan: &scan,
                token: &token,
            };
            let mut searcher = new_searcher();
            let result = searcher.search_reader(
                &scan.matcher,
                reader,
                UTF8(|_, _| panic!("a partial line was treated as a match")),
            );
            assert!(result.is_err());
            assert!(!scan.running(&token));
        }
    }

    #[test]
    fn grep_preserves_bom_decoding_and_final_lines_with_no_newline() {
        let root = temp_project();
        let text = "no hit\r\n中文 needle";
        let utf16: Vec<_> = format!("\u{feff}{text}")
            .encode_utf16()
            .flat_map(u16::to_le_bytes)
            .collect();
        fs::write(root.join("a.txt"), utf16).unwrap();
        fs::write(root.join("b.txt"), format!("\u{feff}{text}")).unwrap();
        let result = handle_grep_sync(
            root.to_str().unwrap(),
            "needle",
            grep_options(10),
            None,
            None,
            &CancellationToken::new(),
        )
        .unwrap();
        assert_eq!(result.total, 2);
        for item in result.items {
            assert_eq!(item.lnum, 2);
            assert_eq!(item.text, "中文 needle");
            assert_eq!(item.spans, [[8, 14]]);
        }
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn grep_literal_and_case_options_work() {
        let root = temp_project();
        fs::write(root.join("sample.txt"), "alpha [one]\nALPHA two\n").unwrap();

        let literal = handle_grep_sync(
            root.to_str().unwrap(),
            "[one]",
            GrepOptions {
                is_regex: false,
                word_regexp: false,
                ignore_case: false,
                max: 20,
                hidden: false,
                no_ignore: false,
                include_globs: Vec::new(),
                exclude_globs: Vec::new(),
                narrow_globs: Vec::new(),
                file_cache: true,
                extended_lines: false,
                threads: 0,
            },
            None,
            None,
            &CancellationToken::new(),
        )
        .unwrap();
        let folded = handle_grep_sync(
            root.to_str().unwrap(),
            "alpha",
            GrepOptions {
                is_regex: false,
                word_regexp: false,
                ignore_case: true,
                max: 20,
                hidden: false,
                no_ignore: false,
                include_globs: Vec::new(),
                exclude_globs: Vec::new(),
                narrow_globs: Vec::new(),
                file_cache: true,
                extended_lines: false,
                threads: 0,
            },
            None,
            None,
            &CancellationToken::new(),
        )
        .unwrap();

        assert_eq!(literal.items.len(), 1);
        assert_eq!(literal.items[0].col, 7);
        assert_eq!(literal.items[0].col_end, 12);
        assert_eq!(folded.items.len(), 2);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn word_grep_preserves_unicode_boundaries_and_all_selected_byte_ranges() {
        let root = temp_project();
        fs::write(
            root.join("sample.txt"),
            "carton cart CART cart_name\r\n购物cart cart2\n-2 a-2 -23\ncafé caféine",
        )
        .unwrap();
        let search = |pattern, is_regex| {
            handle_grep_at(
                &root,
                pattern,
                GrepOptions {
                    is_regex,
                    ignore_case: true,
                    word_regexp: true,
                    ..grep_options(20)
                },
                None,
                None,
                None,
                &CancellationToken::new(),
            )
            .unwrap()
        };
        let literal = search("cart", false);
        assert_eq!(literal.total, 1);
        assert_eq!(literal.items[0].col, 8);
        assert_eq!(literal.items[0].spans, [[8, 12], [13, 17]]);
        // Like rg -w, the character outside each edge must be a non-word
        // character, even when the match itself starts with punctuation.
        let negative = search("-2", false);
        assert_eq!(negative.items[0].spans, [[1, 3]]);
        let regex = search("cart|caf.", true);
        assert_eq!(regex.total, 2);
        assert_eq!(regex.items[0], literal.items[0]);
        assert_eq!(regex.items[1].spans, [[1, 6]]);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn grep_skips_binary_and_truncates_long_lines() {
        let root = temp_project();
        fs::write(root.join("bin.dat"), b"needle\x00binary").unwrap();
        let long = format!("{}needle", "x".repeat(600));
        fs::write(root.join("long.txt"), &long).unwrap();

        let items = handle_grep_sync(
            root.to_str().unwrap(),
            "needle",
            GrepOptions {
                is_regex: false,
                word_regexp: false,
                ignore_case: false,
                max: 20,
                hidden: false,
                no_ignore: false,
                include_globs: Vec::new(),
                exclude_globs: Vec::new(),
                narrow_globs: Vec::new(),
                file_cache: true,
                extended_lines: false,
                threads: 0,
            },
            None,
            None,
            &CancellationToken::new(),
        )
        .unwrap();

        assert_eq!(items.items.len(), 1);
        assert_eq!(items.items[0].path, "long.txt");
        assert!(items.items[0].spans.is_empty());
        assert!(items.items[0].text.len() <= MAX_LINE_BYTES + '…'.len_utf8());
        assert!(items.items[0].text.starts_with('…'));
        assert!(items.items[0].text.ends_with("needle"));
        assert_eq!(items.items[0].col, 601);
        assert_eq!(items.items[0].col_end, 607);
        assert_eq!(items.items[0].skipped, Some(long.len() - MAX_LINE_BYTES));
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn extended_lines_keep_all_hits_and_reject_partial_ranges() {
        let root = temp_project();
        let line = format!("hit{}hit", "x".repeat(MAX_EDIT_BYTES - 6));
        let dense = format!(
            "{}{}",
            "hit".repeat(MAX_SPANS_PER_LINE + 1),
            "x".repeat(600)
        );
        fs::write(root.join("a"), format!("{line}\r\n{line}!\r\n{dense}")).unwrap();
        let mut options = grep_options(10);
        options.extended_lines = true;
        let result = handle_grep_sync(
            root.to_str().unwrap(),
            "hit",
            options,
            None,
            None,
            &CancellationToken::new(),
        )
        .unwrap();
        let items = result.items;
        assert_eq!(items.len(), 3);
        assert_eq!(items[0].text, line);
        assert_eq!(items[0].spans, [[1, 4], [4094, 4097]]);
        assert!(items[1].truncated);
        assert!(items[1].text.starts_with("hit"));
        assert!(
            items[1].spans.is_empty(),
            "the second hit is outside the excerpt"
        );
        assert!(
            items[2].spans.is_empty(),
            "never export a subset of a dense row"
        );
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn extended_line_budget_is_shared_in_path_order() {
        let root = temp_project();
        let line = format!("{}hit", "x".repeat(MAX_LINE_BYTES - 2));
        fs::write(root.join("a"), format!("{line}\n")).unwrap();
        fs::write(
            root.join("z"),
            format!("{}hit\n", format!("{line}\n").repeat(MAX_LONG_ROWS + 1)),
        )
        .unwrap();
        // A later path arrives first. The first long line over budget
        // should degrade just like a line clipped before entering the heap.
        let pattern = grep_regex::RegexMatcher::new("hit").unwrap();
        let scan = GrepScan::new(pattern, MAX_LONG_ROWS + 3, 1000, true, None);
        let token = CancellationToken::new();
        for path in ["z", "a"] {
            scan.visit(
                &mut new_searcher(),
                &scan.matcher,
                &root.join(path),
                path,
                &token,
            );
        }
        let items = scan.finish(&token, None).items;
        assert_eq!(items.len(), MAX_LONG_ROWS + 3);
        assert_eq!(items[0].path, "a");
        assert!(
            items[..MAX_LONG_ROWS]
                .iter()
                .all(|item| item.text == line && item.spans.len() == 1)
        );
        for item in &items[MAX_LONG_ROWS..MAX_LONG_ROWS + 2] {
            assert!(item.truncated && item.spans.is_empty());
            assert_eq!(item.skipped, Some(1));
            assert!(item.text.ends_with("hit"));
        }
        assert_eq!(
            items.last().unwrap().spans,
            [[1, 4]],
            "short lines are independent"
        );
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn clipped_grep_rows_keep_the_match_on_utf8_boundaries() {
        let line = format!("{}命中{}", "🙂".repeat(200), "好".repeat(200));
        for (start, end) in [(0, 4), (800, 806), (line.len() - 3, line.len())] {
            let (text, skipped) = grep_line(&line, start, end);
            let at = start - skipped.unwrap_or(0) + skipped.map_or(0, |_| '…'.len_utf8());
            assert_eq!(&text[at..at + end - start], &line[start..end]);
            assert!(text.len() <= MAX_LINE_BYTES + 2 * '…'.len_utf8());
        }
    }

    #[test]
    fn anchored_grep_reports_original_columns_for_lf_crlf_and_unterminated_lines() {
        let root = temp_project();
        fs::write(root.join("source.txt"), "中hit\nhit\r\nno\n🙂hit\r\nxhit").unwrap();
        let run = |pattern, cached| {
            let mut options = grep_options(10);
            options.is_regex = true;
            handle_grep_sync(
                root.to_str().unwrap(),
                pattern,
                options,
                cached,
                None,
                &CancellationToken::new(),
            )
            .unwrap()
        };
        let result = run("hit$", None);
        assert_eq!(result.total, 4);
        for (item, (row, col)) in result.items.iter().zip([(1, 4), (2, 1), (4, 5), (5, 2)]) {
            assert_eq!((item.lnum, item.col, item.col_end), (row, col, col + 3));
            assert_eq!(item.spans, [[col, col + 3]]);
            assert_eq!(&item.text[col - 1..col + 2], "hit");
            assert!(item.skipped.is_none());
        }
        let exact = run("^hit$", Some(Arc::new(vec!["source.txt".to_owned()])));
        assert_eq!(exact.items, result.items[1..2]);
        assert_eq!(run("hit\\nno", None).total, 0);
        assert_eq!(run("hit\\z", None).total, 4);
        assert_eq!(run("hit\\r", None).total, 0);
        assert_eq!(run("hit\\s$", None).total, 0);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn grep_keeps_complete_nonempty_byte_spans_for_editable_rows_only() {
        let root = temp_project();
        let name = root.join("source.txt");
        fs::write(
            name,
            format!(
                "中🙂hit hit  \r\n{}\n",
                "hit".repeat(MAX_SPANS_PER_LINE + 1)
            ),
        )
        .unwrap();
        let run = |pattern: &str| {
            let mut options = grep_options(10);
            options.is_regex = true;
            handle_grep_sync(
                root.to_str().unwrap(),
                pattern,
                options,
                None,
                None,
                &CancellationToken::new(),
            )
            .unwrap()
        };
        let result = run("hi[t]");
        assert_eq!(result.total, 2);
        assert_eq!(result.items[0].text, "中🙂hit hit  ");
        assert_eq!(result.items[0].spans, [[8, 11], [12, 15]]);
        assert!(result.items[1].spans.is_empty());
        assert!(run("^").items[0].spans.is_empty());
        fs::remove_dir_all(root).unwrap();
    }

    /// The wire format carried a `done` field from the start and nothing ever
    /// set it to false: every request produced exactly one event, so on a cold
    /// walk the panel said `Searching…` until the last file had been read.
    /// A streaming grep has to hand back usable results before the walk ends,
    /// and each batch has to be a correctly ordered snapshot in its own right
    /// — otherwise the rows would reshuffle under the user when the final
    /// batch lands.
    #[test]
    fn a_streaming_grep_reports_before_the_walk_finishes() {
        let root = temp_project();
        for file in 0..24 {
            let body: String = (0..8)
                .map(|line| format!("needle {file} {line}\n"))
                .collect();
            fs::write(root.join(format!("file{file:02}.txt")), body).unwrap();
        }

        let batches: Arc<Mutex<Vec<Vec<GrepItem>>>> = Arc::new(Mutex::new(Vec::new()));
        let collector = Arc::clone(&batches);
        let sink: GrepSink = Arc::new(move |items, _total, _exact| {
            collector.lock().unwrap().push(items);
        });

        let outcome = handle_grep_sync(
            root.to_str().unwrap(),
            "needle",
            GrepOptions {
                is_regex: false,
                word_regexp: false,
                ignore_case: false,
                max: 20,
                hidden: false,
                no_ignore: false,
                include_globs: Vec::new(),
                exclude_globs: Vec::new(),
                narrow_globs: Vec::new(),
                file_cache: true,
                extended_lines: false,
                threads: 0,
            },
            None,
            Some(sink),
            &CancellationToken::new(),
        )
        .unwrap();

        let batches = batches.lock().unwrap();
        assert!(
            !batches.is_empty(),
            "a streaming grep must report at least one partial batch"
        );
        for batch in batches.iter() {
            assert!(!batch.is_empty(), "an empty batch is not worth a repaint");
            assert!(batch.len() <= 20, "a partial batch still honours the cap");
            let mut sorted = batch.clone();
            sorted.sort();
            assert_eq!(
                &sorted, batch,
                "every batch is a correctly ordered snapshot"
            );
        }
        // A batch reports what the walk knew at the time, so a match found
        // later can sort in above it and displace it entirely — that is what
        // "refines" means, and why batches replace rather than accumulate.
        // What they may never contain is a row that is not a real match.
        let every_match: std::collections::BTreeSet<_> = handle_grep_sync(
            root.to_str().unwrap(),
            "needle",
            GrepOptions {
                is_regex: false,
                word_regexp: false,
                ignore_case: false,
                max: 24 * 8,
                hidden: false,
                no_ignore: false,
                include_globs: Vec::new(),
                exclude_globs: Vec::new(),
                narrow_globs: Vec::new(),
                file_cache: true,
                extended_lines: false,
                threads: 0,
            },
            None,
            None,
            &CancellationToken::new(),
        )
        .unwrap()
        .items
        .into_iter()
        .collect();
        for batch in batches.iter() {
            for item in batch {
                assert!(every_match.contains(item), "{item:?} is not a real match");
            }
        }

        // At least one batch has to have been sent while results were still
        // incomplete; otherwise nothing was gained over the old single reply.
        assert!(
            batches.iter().any(|batch| batch != &outcome.items),
            "results must reach the panel before the walk finishes"
        );

        // Streaming must not change what the search actually found.
        assert_eq!(outcome.items.len(), 20);
        assert_eq!(outcome.total, 24 * 8);

        drop(batches);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn invalid_root_returns_a_useful_error() {
        let error = validate_root("/path/that/does/not/exist/simplefinder").unwrap_err();
        assert!(error.contains("cannot access root"));
    }

    /// A capped grep used to hand back whichever matches the walk threads
    /// happened to append first: results were accumulated in completion order
    /// and truncated *before* being sorted, so two identical queries returned
    /// two different subsets and `<C-q>` exported an arbitrary one of them.
    /// The bounded heap has to return the same prefix of the sorted result
    /// every time, and the count it reports has to be the real number of
    /// matches rather than the number that fit.
    #[test]
    fn a_capped_grep_is_deterministic_and_counts_every_match() {
        let root = temp_project();
        // Enough files, and enough matches per file, that the walk needs more
        // than one thread and more than one batch to finish.
        for file in 0..24 {
            let body: String = (0..8)
                .map(|line| format!("needle {file} {line}\n"))
                .collect();
            fs::write(root.join(format!("file{file:02}.txt")), body).unwrap();
        }

        let run = || {
            handle_grep_sync(
                root.to_str().unwrap(),
                "needle",
                GrepOptions {
                    is_regex: false,
                    word_regexp: false,
                    ignore_case: false,
                    max: 20,
                    hidden: false,
                    no_ignore: false,
                    include_globs: Vec::new(),
                    exclude_globs: Vec::new(),
                    narrow_globs: Vec::new(),
                    file_cache: true,
                    extended_lines: false,
                    threads: 0,
                },
                None,
                None,
                &CancellationToken::new(),
            )
            .unwrap()
        };

        let first = run();
        assert_eq!(first.items.len(), 20, "the cap is honoured");
        assert_eq!(
            first.total,
            24 * 8,
            "every match is counted, not just the kept ones"
        );
        assert!(first.total_exact);
        assert!(
            first.total > first.items.len(),
            "the fixture must actually exceed the cap"
        );

        // The kept results are the first `max` of the fully sorted result,
        // which is the only subset a user can reason about.
        let mut sorted = first.items.clone();
        sorted.sort();
        assert_eq!(
            sorted, first.items,
            "results come back in (path, lnum, col) order"
        );
        assert_eq!(first.items[0].path, "file00.txt");
        assert_eq!(first.items[0].lnum, 1);

        for _ in 0..8 {
            let again = run();
            assert_eq!(
                serde_json::to_string(&again.items).unwrap(),
                serde_json::to_string(&first.items).unwrap(),
                "two runs of the same capped query must be byte-identical"
            );
            assert_eq!(again.total, first.total);
        }

        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn count_only_hits_still_stream_progress_and_allow_late_promotions() {
        let root = temp_project();
        fs::write(root.join("b"), "中 hit hit\nhit\n").unwrap();
        fs::write(root.join("z"), "hit\n".repeat(100)).unwrap();
        fs::write(root.join("a"), "hit first\n").unwrap();
        let (tx, rx) = std::sync::mpsc::channel();
        let sink: GrepSink = Arc::new(move |items, total, exact| {
            tx.send((items, total, exact)).unwrap();
        });
        let matcher = grep_regex::RegexMatcher::new("hit").unwrap();
        let scan = GrepScan::new(matcher, 2, 1000, false, Some(sink));
        let matcher = scan.matcher_for_worker();
        let mut searcher = new_searcher();
        let token = CancellationToken::new();

        scan.visit(&mut searcher, &matcher, &root.join("b"), "b", &token);
        let (first, count, exact) = rx.try_recv().unwrap();
        assert_eq!((count, exact), (2, true));
        assert_eq!(first[0].spans, [[5, 8], [9, 12]]);
        assert!(scan.may_place("b"), "equal paths must still compare rows");
        assert!(!scan.may_place("z"));

        *scan.last_flush.lock().unwrap() = Instant::now() - STREAM_INTERVAL;
        scan.visit(&mut searcher, &matcher, &root.join("z"), "z", &token);
        let progress = rx.try_recv().unwrap();
        assert_eq!(progress, (first.clone(), 102, true));

        scan.visit(&mut searcher, &matcher, &root.join("a"), "a", &token);
        let result = scan.finish(&token, None);
        assert_eq!((result.total, result.total_exact), (103, true));
        assert_eq!(result.items[0].path, "a");
        assert_eq!(result.items[1], first[0]);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn a_superseded_stream_does_not_finish_a_page_or_return_a_cache_entry() {
        let root = temp_project();
        fs::write(root.join("file"), "hit hit\n".repeat(100)).unwrap();
        let token = CancellationToken::new();
        let cancel = token.clone();
        let sink: GrepSink = Arc::new(move |_, _, _| cancel.cancel());
        let result = handle_grep_sync(
            root.to_str().unwrap(),
            "hit",
            grep_options(100),
            None,
            Some(sink),
            &token,
        )
        .unwrap();
        assert!(token.is_cancelled());
        assert!(result.items.is_empty());
        assert!(!result.total_exact);
        assert!(result.walked.is_none());
        fs::remove_dir_all(root).unwrap();
    }

    /// Once the ceiling trips, the fast pass has counted files in worker
    /// completion order.  The deterministic replay must replace that result
    /// with the same canonical prefix for a cold walk, a cached list and the
    /// cache opt-out path (which has to collect its list only on fallback).
    #[test]
    fn a_ceiling_tripped_grep_is_deterministic_across_strategies() {
        let root = temp_project();
        for file in 0..120 {
            let body: String = (0..100)
                .map(|line| format!("needle {file} {line}\n"))
                .collect();
            fs::write(root.join(format!("file{file:03}.txt")), body).unwrap();
        }

        let mut options = grep_options(20);
        options.threads = 4;
        let run = |options: GrepOptions, cached: Option<Arc<Vec<String>>>| {
            handle_grep_sync(
                root.to_str().unwrap(),
                "needle",
                options,
                cached,
                None,
                &CancellationToken::new(),
            )
            .unwrap()
        };

        let first = run(options.clone(), None);
        assert!(!first.total_exact, "the fixture must trip the ceiling");
        assert_eq!(first.total, GREP_SCAN_CEILING_MIN);
        assert_eq!(first.items.len(), 20);
        assert_eq!(first.items[0].path, "file000.txt");
        assert_eq!(first.items[0].lnum, 1);
        assert!(
            first.walked.is_none(),
            "an inexact request must not publish its fallback list"
        );

        let expected = serde_json::to_string(&first.items).unwrap();
        for _ in 0..4 {
            let again = run(options.clone(), None);
            assert_eq!(again.total, first.total);
            assert_eq!(serde_json::to_string(&again.items).unwrap(), expected);
        }

        let files = Arc::new(
            (0..120)
                .map(|file| format!("file{file:03}.txt"))
                .collect::<Vec<_>>(),
        );
        for threads in [1, 4] {
            options.threads = threads;
            let cached = run(options.clone(), Some(Arc::clone(&files)));
            assert_eq!(cached.total, first.total);
            assert!(!cached.total_exact);
            assert_eq!(serde_json::to_string(&cached.items).unwrap(), expected);
        }

        options.file_cache = false;
        let opted_out = run(options, None);
        assert_eq!(opted_out.total, first.total);
        assert_eq!(serde_json::to_string(&opted_out.items).unwrap(), expected);
        assert!(opted_out.walked.is_none());

        fs::remove_dir_all(root).unwrap();
    }

    fn grep_options(max: usize) -> GrepOptions {
        GrepOptions {
            is_regex: false,
            word_regexp: false,
            ignore_case: false,
            max,
            hidden: false,
            no_ignore: false,
            include_globs: Vec::new(),
            exclude_globs: Vec::new(),
            narrow_globs: Vec::new(),
            file_cache: true,
            extended_lines: false,
            threads: 0,
        }
    }

    #[test]
    fn parallel_walk_keeps_final_partial_batches_and_sorts_the_whole_list() {
        let root = temp_project();
        let mut expected = Vec::new();
        for dir in 0..4 {
            fs::create_dir(root.join(dir.to_string())).unwrap();
            for i in (0..PATH_BATCH_SIZE + 1).rev() {
                let rel = format!("{dir}/{i:04}.txt");
                fs::write(root.join(&rel), "").unwrap();
                expected.push(rel);
            }
        }
        expected.sort();
        let token = CancellationToken::new();
        for threads in [1, 4] {
            let options = WalkOptions {
                hidden: false,
                no_ignore: false,
                include_globs: &[],
                exclude_globs: &[],
                narrow_globs: &[],
                threads,
            };
            let builder = options.builder(&root).unwrap();
            let paths = walk_files(&builder, &root, &token, None, None, true).unwrap();
            assert_eq!(paths, expected);
        }
        fs::remove_dir_all(root).unwrap();
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn non_utf8_paths_never_alias_real_replacement_characters() {
        use std::{ffi::OsStr, os::unix::ffi::OsStrExt};

        let root = temp_project();
        let valid = "a-\u{fffd}.txt";
        fs::write(root.join(valid), "needle valid\n").unwrap();
        fs::write(
            root.join(OsStr::from_bytes(b"a-\xff.txt")),
            "needle invalid\n",
        )
        .unwrap();
        let cache: FileCache = Arc::new(RwLock::new(CacheState::default()));
        let tracked = begin_file_search(&cache, root.to_str().unwrap())
            .await
            .unwrap();
        let token = CancellationToken::new();
        let options = WalkOptions {
            hidden: false,
            no_ignore: false,
            include_globs: &[],
            exclude_globs: &[],
            narrow_globs: &[],
            threads: 2,
        };
        let files = get_or_walk_files(&cache, &tracked, &options, &token)
            .await
            .unwrap()
            .unwrap();
        assert_eq!(files.as_slice(), [valid]);

        for cached in [None, Some(files.clone())] {
            let result = handle_grep_at(
                &tracked.path,
                "needle",
                grep_options(2),
                cached,
                None,
                None,
                &token,
            )
            .unwrap();
            assert_eq!(result.total, 1);
            assert_eq!(result.items[0].text, "needle valid");
            if let Some(walked) = result.walked {
                assert_eq!(walked, *files);
            }
        }

        // A broad query with caching disabled takes a second walk for the
        // deterministic replay. It must not reopen the valid path twice.
        fs::write(root.join("z"), "needle\n".repeat(GREP_SCAN_CEILING_MIN)).unwrap();
        let mut grep = grep_options(2);
        grep.file_cache = false;
        let result = handle_grep_at(&tracked.path, "needle", grep, None, None, None, &token).unwrap();
        assert!(!result.total_exact);
        assert_eq!(result.items[0].path, valid);
        assert_eq!(result.items[1].path, "z");
        fs::remove_dir_all(root).unwrap();
    }

    /// Interactive grep sends a request per keystroke, and each one used to
    /// re-walk the tree.  A grep that walks now hands its file list back so the
    /// next one can skip the walk — which is only sound if that list is
    /// *exactly* what the file finder would have cached itself.
    #[tokio::test]
    async fn a_walking_grep_publishes_the_list_the_file_finder_would_have() {
        let root = temp_project();
        fs::create_dir_all(root.join("src")).unwrap();
        fs::write(root.join("src/one.txt"), "needle\n").unwrap();
        fs::write(root.join("src/two.txt"), "nothing\n").unwrap();
        fs::write(root.join("three.txt"), "needle\n").unwrap();

        let outcome = handle_grep_sync(
            root.to_str().unwrap(),
            "needle",
            grep_options(20),
            None,
            None,
            &CancellationToken::new(),
        )
        .unwrap();

        let cache: FileCache = Arc::new(RwLock::new(CacheState::default()));
        let tracked = begin_file_search(&cache, root.to_str().unwrap())
            .await
            .unwrap();
        let options = WalkOptions {
            hidden: false,
            no_ignore: false,
            include_globs: &[],
            exclude_globs: &[],
            narrow_globs: &[],
            threads: 0,
        };
        let walked = get_or_walk_files(&cache, &tracked, &options, &CancellationToken::new())
            .await
            .unwrap()
            .unwrap();

        assert_eq!(
            outcome.walked.as_deref(),
            Some(walked.as_slice()),
            "a completed grep walk yields the file finder's list, sorted"
        );

        // And it really does land in the cache the next request reads.
        let key = walk_cache_key(&tracked.path, &options).unwrap();
        assert!(cached_files(&cache, &tracked, &key).await.is_some());
        publish_files(
            &cache,
            &tracked,
            key.clone(),
            Arc::new(outcome.walked.unwrap()),
            &CancellationToken::new(),
        )
        .await;
        assert_eq!(
            cached_files(&cache, &tracked, &key).await.unwrap().as_ref(),
            walked.as_ref()
        );

        fs::remove_dir_all(root).unwrap();
    }

    /// `g:simplefinder_grep_cache = 0` opts out of the shared list, and an
    /// older plugin never sends the field at all.  Both promise the pre-0.5
    /// behaviour, so a walk made for such a request must not build a list:
    /// serve() drops it unread, and sending, buffering and sorting one String
    /// per file in the tree — 100k of them on every keystroke that reaches a
    /// monorepo daemon — is exactly the cost the opt-out exists to avoid.
    #[test]
    fn a_grep_that_opted_out_of_the_cache_builds_no_list() {
        let root = temp_project();
        fs::write(root.join("a.txt"), "needle\n").unwrap();
        fs::write(root.join("b.txt"), "nothing\n").unwrap();

        let mut options = grep_options(20);
        options.file_cache = false;
        let outcome = handle_grep_sync(
            root.to_str().unwrap(),
            "needle",
            options,
            None,
            None,
            &CancellationToken::new(),
        )
        .unwrap();

        assert_eq!(outcome.total, 1, "the grep itself is unaffected");
        assert!(
            outcome.walked.is_none(),
            "a walk nobody asked to share must not collect and sort the tree"
        );

        fs::remove_dir_all(root).unwrap();
    }

    /// The cached list is the whole candidate set: a file missing from it is
    /// not searched, which is what proves the walk was skipped rather than
    /// merely made redundant.
    #[test]
    fn a_cached_grep_reads_the_list_instead_of_the_tree() {
        let root = temp_project();
        fs::write(root.join("a.txt"), "needle\n").unwrap();
        fs::write(root.join("b.txt"), "needle\n").unwrap();

        let walked = handle_grep_sync(
            root.to_str().unwrap(),
            "needle",
            grep_options(20),
            None,
            None,
            &CancellationToken::new(),
        )
        .unwrap();
        assert_eq!(walked.total, 2, "the walk sees both files");

        let from_full_list = handle_grep_sync(
            root.to_str().unwrap(),
            "needle",
            grep_options(20),
            Some(Arc::new(vec!["a.txt".to_owned(), "b.txt".to_owned()])),
            None,
            &CancellationToken::new(),
        )
        .unwrap();
        assert_eq!(
            serde_json::to_string(&from_full_list.items).unwrap(),
            serde_json::to_string(&walked.items).unwrap(),
            "the same files produce the same results whichever way they were found"
        );
        assert_eq!(from_full_list.total, walked.total);
        assert!(
            from_full_list.walked.is_none(),
            "a cached grep walked nothing and must not claim to have"
        );

        let partial = handle_grep_sync(
            root.to_str().unwrap(),
            "needle",
            grep_options(20),
            Some(Arc::new(vec!["a.txt".to_owned()])),
            None,
            &CancellationToken::new(),
        )
        .unwrap();
        assert_eq!(
            partial.items.len(),
            1,
            "only the listed file is searched — the tree is never consulted"
        );
        assert_eq!(partial.items[0].path, "a.txt");

        fs::remove_dir_all(root).unwrap();
    }

    /// A walk the scan ceiling cut short has seen part of the tree.  Caching
    /// that as the project's file list would make every later search blind to
    /// the rest of it, so it must not be published.
    #[test]
    fn a_truncated_walk_publishes_nothing() {
        let root = temp_project();
        let flood: String =
            std::iter::repeat_n("needle\n", GREP_SCAN_CEILING_MIN + 2_000).collect();
        fs::write(root.join("flood.txt"), flood).unwrap();
        fs::write(root.join("quiet.txt"), "nothing\n").unwrap();

        let outcome = handle_grep_sync(
            root.to_str().unwrap(),
            "needle",
            grep_options(1),
            None,
            None,
            &CancellationToken::new(),
        )
        .unwrap();

        assert!(!outcome.total_exact, "the ceiling stopped this scan");
        assert!(
            outcome.walked.is_none(),
            "a partial tree must never be cached as the whole one"
        );

        fs::remove_dir_all(root).unwrap();
    }

    #[tokio::test]
    async fn path_globs_limit_file_walk_and_grep() {
        let root = temp_project();
        fs::create_dir_all(root.join("src")).unwrap();
        fs::create_dir_all(root.join("docs")).unwrap();
        fs::write(root.join("src/keep.rs"), "fn needle() {}\n").unwrap();
        fs::write(root.join("src/skip.generated.rs"), "fn needle() {}\n").unwrap();
        fs::write(root.join("docs/readme.md"), "needle\n").unwrap();

        let include = vec!["*.rs".to_owned()];
        let exclude = vec!["*.generated.rs".to_owned()];
        let cache: FileCache = Arc::new(RwLock::new(CacheState::default()));
        let tracked = begin_file_search(&cache, root.to_str().unwrap())
            .await
            .unwrap();
        let token = CancellationToken::new();
        let options = WalkOptions {
            hidden: false,
            no_ignore: false,
            include_globs: &include,
            exclude_globs: &exclude,
            narrow_globs: &[],
            threads: 0,
        };
        let files = get_or_walk_files(&cache, &tracked, &options, &token)
            .await
            .unwrap()
            .unwrap();
        assert_eq!(files.as_ref(), &["src/keep.rs"]);
        let warm = get_or_walk_files(&cache, &tracked, &options, &token)
            .await
            .unwrap()
            .unwrap();
        assert!(Arc::ptr_eq(&files, &warm));
        let invalid = get_or_walk_files(
            &cache,
            &tracked,
            &WalkOptions {
                include_globs: &["[unclosed".to_owned()],
                ..options
            },
            &token,
        )
        .await
        .unwrap_err();
        assert!(invalid.contains("invalid include glob"));

        // The cache key includes the complete filter snapshot. Reusing this
        // root with another include set must walk/cache a distinct path list.
        let markdown = get_or_walk_files(
            &cache,
            &tracked,
            &WalkOptions {
                hidden: false,
                no_ignore: false,
                include_globs: &["*.md".to_owned()],
                exclude_globs: &[],
                narrow_globs: &[],
                threads: 0,
            },
            &token,
        )
        .await
        .unwrap()
        .unwrap();
        assert_eq!(markdown.as_ref(), &["docs/readme.md"]);
        assert_eq!(cache.read().await.entries.len(), 2);

        let grepped = handle_grep_sync(
            root.to_str().unwrap(),
            "needle",
            GrepOptions {
                is_regex: false,
                word_regexp: false,
                ignore_case: false,
                max: 20,
                hidden: false,
                no_ignore: false,
                include_globs: include,
                exclude_globs: exclude,
                narrow_globs: Vec::new(),
                file_cache: true,
                extended_lines: false,
                threads: 0,
            },
            None,
            None,
            &token,
        )
        .unwrap();
        assert_eq!(grepped.total, 1);
        assert!(grepped.total_exact);
        assert_eq!(grepped.items.len(), 1);
        assert_eq!(grepped.items[0].path, "src/keep.rs");

        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn panel_globs_intersect_normal_walk_rules_before_grep() {
        let root = temp_project();
        fs::create_dir(root.join("src")).unwrap();
        fs::write(root.join(".ignore"), "ignored.rs\n").unwrap();
        for path in [
            "src/keep.rs",
            "src/skip.rs",
            "src/ignored.rs",
            "src/.hidden.rs",
            "src/readme.md",
            "other.rs",
        ] {
            fs::write(root.join(path), "needle\n").unwrap();
        }
        let options = WalkOptions {
            hidden: false,
            no_ignore: false,
            include_globs: &[],
            exclude_globs: &["skip.rs".into()],
            narrow_globs: &["src/**".into(), "*.rs".into()],
            threads: 2,
        };
        let token = CancellationToken::new();
        let run = |opts: &WalkOptions| {
            let builder = opts.builder(&root).unwrap();
            walk_files(&builder, &root, &token, None, None, true).unwrap()
        };
        assert_eq!(run(&options), ["src/keep.rs"]);
        let base = WalkOptions {
            narrow_globs: &[],
            ..options
        };
        assert_ne!(
            walk_cache_key(&root, &base).unwrap(),
            walk_cache_key(&root, &options).unwrap()
        );
        assert_eq!(run(&base), ["other.rs", "src/keep.rs", "src/readme.md"]);
        assert!(
            run(&WalkOptions {
                include_globs: &["*.md".into()],
                ..options
            })
            .is_empty()
        );
        assert_eq!(
            run(&WalkOptions {
                no_ignore: true,
                hidden: true,
                ..options
            }),
            ["src/.hidden.rs", "src/ignored.rs", "src/keep.rs"]
        );
        for file_cache in [true, false] {
            let grep = handle_grep_sync(
                root.to_str().unwrap(),
                "needle",
                GrepOptions {
                    file_cache,
                    narrow_globs: options.narrow_globs.to_vec(),
                    exclude_globs: options.exclude_globs.to_vec(),
                    ..grep_options(5)
                },
                None,
                None,
                &token,
            )
            .unwrap();
            assert_eq!(grep.total, 1);
            assert_eq!(grep.items[0].path, "src/keep.rs");
        }
        for patterns in [
            vec!["[unclosed".into()],
            vec!["!*.rs".into()],
            vec!["# comment".into()],
            vec!["*.rs".into(); MAX_PATH_GLOBS],
        ] {
            assert!(
                WalkOptions {
                    narrow_globs: &patterns,
                    ..options
                }
                .builder(&root)
                .is_err()
            );
        }
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn invalid_or_inverted_path_globs_are_rejected() {
        let root = temp_project();
        let malformed = build_path_overrides(&root, &["[unclosed".to_owned()], &[])
            .expect_err("an invalid glob must not silently match the wrong files");
        assert!(malformed.contains("invalid include glob"));

        let inverted = build_path_overrides(&root, &["!*.rs".to_owned()], &[])
            .expect_err("the separate include/exclude API must not be inverted with !");
        assert!(inverted.contains("must not start with !"));
        fs::remove_dir_all(root).unwrap();
    }

    use std::time::Duration;

    #[tokio::test]
    async fn retired_walks_cannot_rewarm_the_cache_or_send_final_results() {
        let path = temp_project();
        let cache: FileCache = Arc::new(RwLock::new(CacheState::default()));
        let options = WalkOptions {
            hidden: false,
            no_ignore: false,
            include_globs: &[],
            exclude_globs: &[],
            narrow_globs: &[],
            threads: 1,
        };
        let before_files = begin_file_search(&cache, path.to_str().unwrap())
            .await
            .unwrap();
        let before_grep = begin_file_search(&cache, path.to_str().unwrap())
            .await
            .unwrap();
        let token = CancellationToken::new();
        let key = walk_cache_key(&before_files.path, &options).unwrap();
        publish_files(
            &cache,
            &before_grep,
            key.clone(),
            Arc::new(vec!["stale".into()]),
            &token,
        )
        .await;
        assert!(cached_files(&cache, &before_files, &key).await.is_some());

        invalidate_file_cache(&cache, &[before_files.path.join("retired")]).await;
        let after = begin_file_search(&cache, path.to_str().unwrap())
            .await
            .unwrap();
        assert!(cached_files(&cache, &after, &key).await.is_none());
        assert!(
            !publish_files(
                &cache,
                &before_files,
                key.clone(),
                Arc::new(vec!["retired".into()]),
                &token,
            )
            .await
        );
        assert!(
            !publish_files(
                &cache,
                &before_grep,
                key.clone(),
                Arc::new(vec!["retired".into()]),
                &token,
            )
            .await
        );
        assert!(cached_files(&cache, &after, &key).await.is_none());

        let (sender, mut receiver) = tokio::sync::mpsc::channel(2);
        let tx = EventTx::new(sender);
        let late = Event::Error {
            id: 41,
            message: "retired search".into(),
        };
        let fresh = Event::Error {
            id: 42,
            message: "current search".into(),
        };
        send_search_event(&tx, &late, &cache, &before_files, &token).await;
        send_search_event(&tx, &late, &cache, &before_grep, &token).await;
        send_search_event(&tx, &fresh, &cache, &after, &token).await;
        let received: serde_json::Value =
            serde_json::from_str(&receiver.try_recv().unwrap()).unwrap();
        assert_eq!(received["id"], 42);
        assert!(receiver.try_recv().is_err());
        fs::remove_dir_all(path).unwrap();
    }

    fn cache_entry(age: Duration) -> CacheEntry {
        CacheEntry {
            root: PathBuf::new(),
            files: Arc::new(Vec::new()),
            created: Instant::now() - age,
        }
    }

    #[test]
    fn stale_cache_entries_are_dropped() {
        // The TTL used to decide only whether an entry could be *served*;
        // nothing ever removed it, so the daemon retained the full path list
        // of every project searched for the lifetime of the session.
        let mut cache = HashMap::new();
        cache.insert("fresh".to_string(), cache_entry(Duration::from_secs(0)));
        cache.insert(
            "stale".to_string(),
            cache_entry(Duration::from_secs(CACHE_TTL_SECS + 1)),
        );

        prune_cache(&mut cache);

        assert!(cache.contains_key("fresh"));
        assert!(
            !cache.contains_key("stale"),
            "an expired entry must be evicted"
        );
    }

    #[test]
    fn the_cache_is_bounded_and_evicts_the_oldest() {
        let mut cache = HashMap::new();
        // All fresh, so only the size bound can evict. Ages are staggered so
        // "oldest" is well defined.
        for i in 0..(CACHE_MAX_ROOTS + 4) {
            cache.insert(
                format!("root{i}"),
                cache_entry(Duration::from_millis(i as u64)),
            );
        }

        prune_cache(&mut cache);

        assert_eq!(cache.len(), CACHE_MAX_ROOTS);
        // The four highest indices are the oldest, so they are the ones gone.
        for i in (CACHE_MAX_ROOTS)..(CACHE_MAX_ROOTS + 4) {
            assert!(
                !cache.contains_key(&format!("root{i}")),
                "root{i} should have been evicted"
            );
        }
        assert!(cache.contains_key("root0"), "the newest entry must survive");
    }
}
