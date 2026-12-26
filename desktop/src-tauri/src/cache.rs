//! Offline audio cache: streamed downloads, an atomic JSON index and the `cadence-cache` protocol.

use http::{header, Method, Request, Response, StatusCode};
use serde::{Deserialize, Serialize};
use std::cmp::Reverse;
use std::collections::HashMap;
use std::fs::{self, File};
use std::future::Future;
use std::io::{self, ErrorKind, Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use tokio::io::AsyncWriteExt;

const CONNECT_TIMEOUT: Duration = Duration::from_secs(15);
/// Longest silence allowed while waiting for the response or the next piece of it.
const READ_TIMEOUT: Duration = Duration::from_secs(30);
/// No single track is allowed to be larger than this.
const MAX_FILE_BYTES: u64 = 2 * 1024 * 1024 * 1024;
/// Largest slice the protocol handler reads into memory for one request.
const MAX_RANGE_BYTES: u64 = 8 * 1024 * 1024;
const OPEN_RANGE_BYTES: u64 = 2 * 1024 * 1024;
const POLL: Duration = Duration::from_millis(200);
const PROGRESS_EVERY: Duration = Duration::from_millis(250);

pub const CANCELLED: &str = "Download cancelled";

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CachedTrackRecord {
    pub id: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub duration_sec: i64,
    pub artwork_url: Option<String>,
    pub file_name: String,
    pub mime_type: String,
    pub byte_size: u64,
    pub saved_at: u64,
    /// Accounts that downloaded this file. Empty only for files cached by 0.5.x.
    #[serde(default)]
    pub owners: Vec<String>,
    /// Only automatic downloads are removed to stay under the size limit.
    #[serde(default)]
    pub automatic: bool,
    #[serde(default)]
    pub last_played_at: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub gain_db: Option<f64>,
}

impl CachedTrackRecord {
    fn last_used(&self) -> u64 {
        self.saved_at.max(self.last_played_at)
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CacheTrackInput {
    pub id: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub duration_sec: i64,
    pub artwork_url: Option<String>,
    #[serde(default)]
    pub gain_db: Option<f64>,
    pub owner: String,
    #[serde(default)]
    pub automatic: bool,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CacheStats {
    pub count: usize,
    pub total_bytes: u64,
    pub automatic_bytes: u64,
    pub limit_bytes: u64,
    pub cache_dir: String,
}

#[derive(Debug, Clone, Copy, Serialize)]
pub struct DownloadProgress {
    pub received: u64,
    pub total: Option<u64>,
}

type Entries = HashMap<String, CachedTrackRecord>;

pub struct CacheManager {
    root_dir: PathBuf,
    index_path: PathBuf,
    entries: Mutex<Entries>,
    /// Running downloads and their cancel flags, by track id.
    active: Mutex<HashMap<String, Arc<AtomicBool>>>,
    /// 0 means no limit.
    /// The list on disk exists but could not be read.
    unread_index: AtomicBool,
    limit_bytes: AtomicU64,
    part_counter: AtomicU64,
    http: reqwest::Client,
    read_timeout: Duration,
}

/// Removes the temporary file unless the download was committed.
struct PartFile {
    path: PathBuf,
    keep: bool,
}

impl Drop for PartFile {
    fn drop(&mut self) {
        if !self.keep {
            let _ = fs::remove_file(&self.path);
        }
    }
}

/// Forgets the cancel flag when a download ends, however it ends.
struct ActiveGuard<'a> {
    manager: &'a CacheManager,
    id: String,
}

impl Drop for ActiveGuard<'_> {
    fn drop(&mut self) {
        lock(&self.manager.active).remove(&self.id);
    }
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(|e| e.into_inner())
}

fn now_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}

/// A readable stem plus a hash, so ids that sanitise to the same text keep separate files.
fn file_stem(track_id: &str) -> String {
    let safe: String = track_id
        .chars()
        .take(64)
        .map(|c| {
            if c.is_ascii_alphanumeric() || c == '-' || c == '_' {
                c
            } else {
                '_'
            }
        })
        .collect();
    let hash = track_id
        .bytes()
        .fold(0xcbf2_9ce4_8422_2325_u64, |acc, byte| {
            (acc ^ u64::from(byte)).wrapping_mul(0x0000_0100_0000_01b3)
        });
    let stem = if safe.is_empty() { "track" } else { &safe };
    format!("{stem}-{hash:016x}")
}

fn extension_for(mime_type: &str) -> &'static str {
    match mime_type {
        "audio/mp4" | "audio/x-m4a" | "audio/aac" | "video/mp4" => "m4a",
        "audio/flac" | "audio/x-flac" => "flac",
        "audio/ogg" | "application/ogg" | "audio/opus" => "ogg",
        "audio/wav" | "audio/x-wav" => "wav",
        "audio/webm" | "video/webm" => "weba",
        _ => "mp3",
    }
}

fn is_audio_type(mime_type: &str) -> bool {
    mime_type.starts_with("audio/")
        || matches!(
            mime_type,
            "application/ogg" | "video/mp4" | "video/webm" | "application/octet-stream"
        )
}

/// The container type, read from the first bytes.
fn sniff_audio(head: &[u8]) -> Option<&'static str> {
    if head.starts_with(b"ID3") {
        return Some("audio/mpeg");
    }
    if head.len() >= 2 && head[0] == 0xFF && (head[1] & 0xE0) == 0xE0 {
        return Some(if head[1] & 0x06 == 0 {
            "audio/aac"
        } else {
            "audio/mpeg"
        });
    }
    if head.starts_with(b"fLaC") {
        return Some("audio/flac");
    }
    if head.starts_with(b"OggS") {
        return Some("audio/ogg");
    }
    if head.len() >= 12 && head.starts_with(b"RIFF") && &head[8..12] == b"WAVE" {
        return Some("audio/wav");
    }
    if head.len() >= 8 && &head[4..8] == b"ftyp" {
        return Some("audio/mp4");
    }
    if head.starts_with(&[0x1A, 0x45, 0xDF, 0xA3]) {
        return Some("audio/webm");
    }
    if head.starts_with(b"FORM") {
        return Some("audio/aiff");
    }
    None
}

/// Error pages and API errors answered with status 200 start like this.
fn looks_like_text(head: &[u8]) -> bool {
    let trimmed: Vec<u8> = head
        .iter()
        .copied()
        .skip_while(|b| b.is_ascii_whitespace() || matches!(b, 0xEF | 0xBB | 0xBF))
        .take(1)
        .collect();
    matches!(trimmed.first(), Some(b'<' | b'{' | b'['))
}

/// Waits for `future`, giving up after `idle` of silence or as soon as `cancel` is set.
async fn watched<F: Future>(
    future: F,
    idle: Duration,
    cancel: &AtomicBool,
) -> Result<F::Output, String> {
    let mut future = std::pin::pin!(future);
    let started = Instant::now();
    loop {
        if cancel.load(Ordering::SeqCst) {
            return Err(CANCELLED.to_string());
        }
        if let Ok(output) = tokio::time::timeout(POLL.min(idle), &mut future).await {
            return Ok(output);
        }
        if started.elapsed() >= idle {
            return Err("The server stopped sending data".to_string());
        }
    }
}

/// Reads a file that a backup or virus scanner may hold for a moment.
fn read_patiently(path: &Path) -> io::Result<Vec<u8>> {
    let mut tries = 0;
    loop {
        match fs::read(path) {
            Err(e) if e.kind() != ErrorKind::NotFound && tries < 10 => {
                tries += 1;
                std::thread::sleep(Duration::from_millis(50));
            }
            result => return result,
        }
    }
}

impl CacheManager {
    pub fn new(app_data_dir: PathBuf) -> Result<Self, String> {
        Self::with_read_timeout(app_data_dir, READ_TIMEOUT)
    }

    fn with_read_timeout(app_data_dir: PathBuf, read_timeout: Duration) -> Result<Self, String> {
        let root_dir = app_data_dir.join("offline_cache");
        fs::create_dir_all(&root_dir)
            .map_err(|e| format!("Failed to create offline cache dir: {e}"))?;
        let index_path = root_dir.join("index.json");

        // Downloads interrupted by a crash or shutdown.
        if let Ok(files) = fs::read_dir(&root_dir) {
            for file in files.flatten() {
                if file.path().extension().is_some_and(|ext| ext == "part") {
                    let _ = fs::remove_file(file.path());
                }
            }
        }

        let mut map = HashMap::new();
        let list = read_patiently(&index_path)
            .and_then(|raw| Ok(serde_json::from_slice::<Vec<CachedTrackRecord>>(&raw)?));
        let unread = match list {
            Ok(list) => {
                for rec in list {
                    if Self::is_safe_file_name(&rec.file_name)
                        && root_dir.join(&rec.file_name).exists()
                    {
                        map.insert(rec.id.clone(), rec);
                    }
                }
                false
            }
            Err(e) => e.kind() != ErrorKind::NotFound,
        };

        // No overall timeout: a large file on a slow line is fine while data keeps arriving.
        let http = reqwest::Client::builder()
            .connect_timeout(CONNECT_TIMEOUT)
            .build()
            .map_err(|e| format!("Failed to create HTTP client: {e}"))?;

        Ok(Self {
            root_dir,
            index_path,
            entries: Mutex::new(map),
            active: Mutex::new(HashMap::new()),
            unread_index: AtomicBool::new(unread),
            limit_bytes: AtomicU64::new(0),
            part_counter: AtomicU64::new(0),
            http,
            read_timeout,
        })
    }

    fn is_safe_file_name(name: &str) -> bool {
        !name.is_empty()
            && !name.contains("..")
            && Path::new(name).file_name().and_then(|n| n.to_str()) == Some(name)
    }

    fn delete_file(&self, record: &CachedTrackRecord) {
        if Self::is_safe_file_name(&record.file_name) {
            let _ = fs::remove_file(self.root_dir.join(&record.file_name));
        }
    }

    fn persist_index_locked(&self, map: &Entries) -> Result<(), String> {
        let mut records: Vec<&CachedTrackRecord> = map.values().collect();
        records.sort_by_key(|a| Reverse(a.saved_at));
        let json = serde_json::to_string_pretty(&records)
            .map_err(|e| format!("Failed to serialize cache index: {e}"))?;
        if self.unread_index.load(Ordering::SeqCst) {
            // Kept aside instead of written over: it is the only list of the files already here.
            fs::rename(&self.index_path, self.root_dir.join("index.broken.json"))
                .map_err(|e| format!("The download list is in use by another program: {e}"))?;
            self.unread_index.store(false, Ordering::SeqCst);
        }
        let tmp = self.root_dir.join("index.json.tmp");
        // On disk before it replaces the old list, so a power cut cannot leave an empty one.
        File::create(&tmp)
            .and_then(|mut file| {
                file.write_all(json.as_bytes())?;
                file.sync_all()
            })
            .map_err(|e| format!("Failed to write cache index: {e}"))?;
        fs::rename(&tmp, &self.index_path)
            .map_err(|e| format!("Failed to finalize cache index: {e}"))?;
        Ok(())
    }

    /// Files cached before accounts had their own lists go to the first account that asks.
    fn adopt_locked(&self, map: &mut Entries, owner: &str) {
        let mut changed = false;
        for record in map.values_mut() {
            if record.owners.is_empty() {
                record.owners.push(owner.to_string());
                changed = true;
            }
        }
        if changed {
            let _ = self.persist_index_locked(map);
        }
    }

    pub fn list(&self, owner: &str) -> Vec<CachedTrackRecord> {
        let mut map = lock(&self.entries);
        self.adopt_locked(&mut map, owner);
        let mut out: Vec<CachedTrackRecord> = map
            .values()
            .filter(|r| r.owners.iter().any(|o| o == owner))
            .cloned()
            .collect();
        out.sort_by_key(|a| Reverse(a.saved_at));
        out
    }

    pub fn stats(&self, owner: &str) -> CacheStats {
        let records = self.list(owner);
        CacheStats {
            count: records.len(),
            total_bytes: records.iter().map(|r| r.byte_size).sum(),
            automatic_bytes: records
                .iter()
                .filter(|r| r.automatic)
                .map(|r| r.byte_size)
                .sum(),
            limit_bytes: self.limit_bytes.load(Ordering::SeqCst),
            cache_dir: self.root_dir.to_string_lossy().to_string(),
        }
    }

    pub fn get(&self, track_id: &str) -> Option<CachedTrackRecord> {
        lock(&self.entries).get(track_id).cloned()
    }

    pub fn set_limit(&self, bytes: u64) -> Result<(), String> {
        self.limit_bytes.store(bytes, Ordering::SeqCst);
        let mut map = lock(&self.entries);
        if self.evict_locked(&mut map, None) {
            self.persist_index_locked(&map)?;
        }
        Ok(())
    }

    /// Removes automatic downloads, least recently played first, until the limit holds.
    fn evict_locked(&self, map: &mut Entries, keep: Option<&str>) -> bool {
        let limit = self.limit_bytes.load(Ordering::SeqCst);
        if limit == 0 {
            return false;
        }
        let mut total: u64 = map.values().map(|r| r.byte_size).sum();
        if total <= limit {
            return false;
        }
        let mut candidates: Vec<(u64, String)> = map
            .values()
            .filter(|r| r.automatic && Some(r.id.as_str()) != keep)
            .map(|r| (r.last_used(), r.id.clone()))
            .collect();
        candidates.sort();
        let mut removed = false;
        for (_, id) in candidates {
            if total <= limit {
                break;
            }
            if let Some(record) = map.remove(&id) {
                total = total.saturating_sub(record.byte_size);
                self.delete_file(&record);
                removed = true;
            }
        }
        removed
    }

    /// Room an automatic download can get without touching anything the listener asked for.
    fn automatic_room(&self) -> u64 {
        let limit = self.limit_bytes.load(Ordering::SeqCst);
        if limit == 0 {
            return MAX_FILE_BYTES;
        }
        let kept: u64 = lock(&self.entries)
            .values()
            .filter(|r| !r.automatic)
            .map(|r| r.byte_size)
            .sum();
        limit.saturating_sub(kept).min(MAX_FILE_BYTES)
    }

    pub fn touch(&self, track_id: &str) -> Result<(), String> {
        let mut map = lock(&self.entries);
        if let Some(record) = map.get_mut(track_id) {
            record.last_played_at = now_secs();
            self.persist_index_locked(&map)?;
        }
        Ok(())
    }

    pub fn cancel(&self, track_id: &str) {
        if let Some(flag) = lock(&self.active).get(track_id) {
            flag.store(true, Ordering::SeqCst);
        }
    }

    /// Adds `track.owner` to a file that is already here.
    fn claim_existing(
        &self,
        track: &CacheTrackInput,
    ) -> Result<Option<CachedTrackRecord>, String> {
        let mut map = lock(&self.entries);
        let Some(record) = map.get_mut(&track.id) else {
            return Ok(None);
        };
        if !self.root_dir.join(&record.file_name).exists() {
            map.remove(&track.id);
            return Ok(None);
        }
        if !record.owners.contains(&track.owner) {
            record.owners.push(track.owner.clone());
        }
        // A file someone asked for stays asked for.
        record.automatic = record.automatic && track.automatic;
        let found = record.clone();
        self.persist_index_locked(&map)?;
        Ok(Some(found))
    }

    pub async fn download(
        &self,
        track: CacheTrackInput,
        url: String,
        bearer_token: Option<String>,
        mut on_progress: impl FnMut(DownloadProgress),
    ) -> Result<CachedTrackRecord, String> {
        if let Some(existing) = self.claim_existing(&track)? {
            return Ok(existing);
        }

        let cancel = Arc::new(AtomicBool::new(false));
        {
            let mut active = lock(&self.active);
            if active.contains_key(&track.id) {
                return Err("This song is already downloading".to_string());
            }
            active.insert(track.id.clone(), cancel.clone());
        }
        let _active = ActiveGuard {
            manager: self,
            id: track.id.clone(),
        };

        let mut request = self.http.get(&url);
        if let Some(token) = bearer_token.as_deref().filter(|t| !t.is_empty()) {
            request = request.bearer_auth(token);
        }
        // Errors are reported without the URL: Subsonic URLs carry a sign-in token.
        let mut response = watched(request.send(), self.read_timeout, &cancel)
            .await?
            .map_err(|e| format!("Download failed: {}", e.without_url()))?;

        if response.status() != reqwest::StatusCode::OK {
            return Err(format!("Server returned HTTP {}", response.status()));
        }
        if response
            .headers()
            .get("x-cadence-preview")
            .is_some_and(|v| v.as_bytes() == b"1")
        {
            return Err("Only a preview of this song is available".to_string());
        }
        let declared_type = response
            .headers()
            .get(reqwest::header::CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
            .map(|s| s.split(';').next().unwrap_or("").trim().to_ascii_lowercase())
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "application/octet-stream".to_string());
        if !is_audio_type(&declared_type) {
            return Err(format!("The server sent {declared_type}, not audio"));
        }

        let expected = response.content_length();
        let room = if track.automatic {
            self.automatic_room()
        } else {
            MAX_FILE_BYTES
        };
        let too_large = if track.automatic {
            "Offline storage limit reached"
        } else {
            "The file is too large to store"
        };
        if expected.is_some_and(|length| length > room) {
            return Err(too_large.to_string());
        }

        let stem = file_stem(&track.id);
        let mut part = PartFile {
            path: self.root_dir.join(format!(
                "{stem}.{}.part",
                self.part_counter.fetch_add(1, Ordering::SeqCst)
            )),
            keep: false,
        };
        let mut file = tokio::fs::File::create(&part.path)
            .await
            .map_err(|e| format!("Failed to create temp cache file: {e}"))?;

        let mut head: Vec<u8> = Vec::with_capacity(16);
        let mut received = 0_u64;
        let mut reported = Instant::now();
        on_progress(DownloadProgress {
            received,
            total: expected,
        });
        while let Some(chunk) = watched(response.chunk(), self.read_timeout, &cancel)
            .await?
            .map_err(|e| format!("Failed reading stream body: {}", e.without_url()))?
        {
            received += chunk.len() as u64;
            if received > room {
                return Err(too_large.to_string());
            }
            if head.len() < 16 {
                head.extend(chunk.iter().take(16 - head.len()));
            }
            file.write_all(&chunk)
                .await
                .map_err(|e| format!("Failed to write cache file: {e}"))?;
            if reported.elapsed() >= PROGRESS_EVERY {
                reported = Instant::now();
                on_progress(DownloadProgress {
                    received,
                    total: expected,
                });
            }
        }
        file.flush()
            .await
            .map_err(|e| format!("Failed to flush cache file: {e}"))?;
        file.sync_all()
            .await
            .map_err(|e| format!("Failed to save cache file: {e}"))?;
        drop(file);

        if received == 0 {
            return Err("Downloaded empty audio stream".to_string());
        }
        if expected.is_some_and(|length| length != received) {
            return Err("The download was cut off".to_string());
        }
        let sniffed = sniff_audio(&head);
        if looks_like_text(&head) || (declared_type == "application/octet-stream" && sniffed.is_none())
        {
            return Err("The server did not send audio".to_string());
        }
        let mime_type = if declared_type == "application/octet-stream" {
            sniffed.unwrap_or("audio/mpeg").to_string()
        } else {
            declared_type
        };

        let file_name = format!("{stem}.{}", extension_for(&mime_type));
        let record = CachedTrackRecord {
            id: track.id.clone(),
            title: track.title,
            artist: track.artist,
            album: track.album,
            duration_sec: track.duration_sec,
            artwork_url: track.artwork_url,
            file_name,
            mime_type,
            byte_size: received,
            saved_at: now_secs(),
            owners: vec![track.owner],
            automatic: track.automatic,
            last_played_at: 0,
            gain_db: track.gain_db,
        };

        let mut map = lock(&self.entries);
        if cancel.load(Ordering::SeqCst) {
            return Err(CANCELLED.to_string());
        }
        let destination = self.root_dir.join(&record.file_name);
        fs::rename(&part.path, &destination)
            .map_err(|e| format!("Failed to commit cache file: {e}"))?;
        part.keep = true;
        map.insert(record.id.clone(), record.clone());
        self.evict_locked(&mut map, Some(&record.id));
        self.persist_index_locked(&map)?;
        Ok(record)
    }

    /// Takes the song off one account's list; the file goes when no account wants it.
    pub fn remove(&self, owner: &str, track_id: &str) -> Result<bool, String> {
        let mut map = lock(&self.entries);
        let Some(record) = map.get_mut(track_id) else {
            return Ok(false);
        };
        record.owners.retain(|o| o != owner);
        if record.owners.is_empty() {
            if let Some(removed) = map.remove(track_id) {
                self.delete_file(&removed);
            }
        }
        self.persist_index_locked(&map)?;
        Ok(true)
    }

    pub fn clear(&self, owner: &str) -> Result<(), String> {
        let ids: Vec<String> = self.list(owner).into_iter().map(|r| r.id).collect();
        for id in ids {
            self.remove(owner, &id)?;
        }
        Ok(())
    }

    pub fn serve_protocol_request(&self, req: &Request<Vec<u8>>) -> Response<Vec<u8>> {
        if req.method() == Method::OPTIONS {
            return Response::builder()
                .status(StatusCode::NO_CONTENT)
                .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, "*")
                .header(header::ACCESS_CONTROL_ALLOW_METHODS, "GET, HEAD, OPTIONS")
                .header(header::ACCESS_CONTROL_ALLOW_HEADERS, "Range, Content-Type")
                .body(Vec::new())
                .unwrap();
        }

        let raw_path = req.uri().path().trim_start_matches('/');
        let decoded_id = urlencoding::decode(raw_path)
            .map(|c| c.into_owned())
            .unwrap_or_else(|_| raw_path.to_string());

        let plain = |status: StatusCode, body: &[u8]| {
            Response::builder()
                .status(status)
                .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, "*")
                .body(body.to_vec())
                .unwrap()
        };

        let Some(rec) = self.get(&decoded_id) else {
            return plain(StatusCode::NOT_FOUND, b"Track not cached");
        };
        let Ok(mut file) = File::open(self.root_dir.join(&rec.file_name)) else {
            return plain(StatusCode::NOT_FOUND, b"Cached file missing");
        };
        let Ok(meta) = file.metadata() else {
            return plain(StatusCode::INTERNAL_SERVER_ERROR, b"");
        };
        let total = meta.len();
        if total == 0 {
            return plain(StatusCode::NO_CONTENT, b"");
        }

        let audio = |status: StatusCode, length: u64| {
            Response::builder()
                .status(status)
                .header(header::CONTENT_TYPE, rec.mime_type.as_str())
                .header(header::ACCEPT_RANGES, "bytes")
                .header(header::CONTENT_LENGTH, length.to_string())
                .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, "*")
                .header(
                    header::ACCESS_CONTROL_EXPOSE_HEADERS,
                    "Content-Range, Accept-Ranges, Content-Length",
                )
        };

        if req.method() == Method::HEAD {
            return audio(StatusCode::OK, total).body(Vec::new()).unwrap();
        }

        let range = req
            .headers()
            .get(header::RANGE)
            .and_then(|v| v.to_str().ok())
            .and_then(|v| v.strip_prefix("bytes="));
        if let Some(spec) = range {
            let first_spec = spec.split(',').next().unwrap_or("").trim();
            let mut parts = first_spec.splitn(2, '-');
            let start_part = parts.next().unwrap_or("").trim();
            let end_part = parts.next().unwrap_or("").trim();

            let start: u64 = if start_part.is_empty() {
                total.saturating_sub(end_part.parse::<u64>().unwrap_or(0))
            } else {
                start_part.parse::<u64>().unwrap_or(0)
            };
            let end: u64 = if start_part.is_empty() || end_part.is_empty() {
                start.saturating_add(OPEN_RANGE_BYTES - 1)
            } else {
                end_part.parse::<u64>().unwrap_or(total - 1)
            };

            if start >= total || start > end {
                return Response::builder()
                    .status(StatusCode::RANGE_NOT_SATISFIABLE)
                    .header(header::CONTENT_RANGE, format!("bytes */{total}"))
                    .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, "*")
                    .body(Vec::new())
                    .unwrap();
            }
            let end = end
                .min(total - 1)
                .min(start.saturating_add(MAX_RANGE_BYTES - 1));
            let len = end - start + 1;
            let mut buf = vec![0u8; len as usize];
            if file.seek(SeekFrom::Start(start)).is_err() || file.read_exact(&mut buf).is_err() {
                return plain(StatusCode::INTERNAL_SERVER_ERROR, b"");
            }
            return audio(StatusCode::PARTIAL_CONTENT, len)
                .header(header::CONTENT_RANGE, format!("bytes {start}-{end}/{total}"))
                .body(buf)
                .unwrap();
        }

        let mut buf = Vec::with_capacity(total as usize);
        if file.read_to_end(&mut buf).is_err() {
            return plain(StatusCode::INTERNAL_SERVER_ERROR, b"");
        }
        audio(StatusCode::OK, total).body(buf).unwrap()
    }
}

pub type SharedCache = Arc<CacheManager>;

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;
    use std::net::TcpListener;
    use std::thread;

    struct TempDir(PathBuf);

    impl TempDir {
        fn new() -> Self {
            static NEXT: AtomicU64 = AtomicU64::new(0);
            let path = std::env::temp_dir().join(format!(
                "cadence-cache-test-{}-{}",
                std::process::id(),
                NEXT.fetch_add(1, Ordering::SeqCst)
            ));
            let _ = fs::remove_dir_all(&path);
            fs::create_dir_all(&path).unwrap();
            Self(path)
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    struct Reply {
        head: String,
        body: Vec<u8>,
        /// Keep the connection open this long after sending, without sending more.
        hold: Duration,
    }

    fn reply(status: &str, content_type: &str, body: &[u8]) -> Reply {
        Reply {
            head: format!(
                "HTTP/1.1 {status}\r\nContent-Type: {content_type}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                body.len()
            ),
            body: body.to_vec(),
            hold: Duration::ZERO,
        }
    }

    /// Answers one request with `reply` and returns the URL to ask.
    fn serve(reply: Reply) -> String {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}/stream", listener.local_addr().unwrap());
        thread::spawn(move || {
            if let Ok((mut socket, _)) = listener.accept() {
                let mut request = [0u8; 4096];
                let _ = socket.read(&mut request);
                let _ = socket.write_all(reply.head.as_bytes());
                let _ = socket.write_all(&reply.body);
                let _ = socket.flush();
                thread::sleep(reply.hold);
            }
        });
        url
    }

    fn mp3(size: usize) -> Vec<u8> {
        let mut bytes = b"ID3".to_vec();
        bytes.resize(size, 7);
        bytes
    }

    fn track(id: &str, owner: &str, automatic: bool) -> CacheTrackInput {
        CacheTrackInput {
            id: id.to_string(),
            title: format!("Title {id}"),
            artist: "Artist".into(),
            album: "Album".into(),
            duration_sec: 180,
            artwork_url: None,
            gain_db: Some(-6.5),
            owner: owner.to_string(),
            automatic,
        }
    }

    fn runtime() -> tokio::runtime::Runtime {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .unwrap()
    }

    fn manager(dir: &TempDir) -> CacheManager {
        CacheManager::with_read_timeout(dir.0.clone(), Duration::from_millis(900)).unwrap()
    }

    fn fetch(
        cache: &CacheManager,
        input: CacheTrackInput,
        url: String,
    ) -> Result<CachedTrackRecord, String> {
        runtime().block_on(cache.download(input, url, None, |_| {}))
    }

    fn part_files(dir: &TempDir) -> usize {
        fs::read_dir(dir.0.join("offline_cache"))
            .unwrap()
            .flatten()
            .filter(|f| f.path().extension().is_some_and(|e| e == "part"))
            .count()
    }

    #[test]
    fn stores_audio_under_its_final_name_and_reloads_it() {
        let dir = TempDir::new();
        let cache = manager(&dir);
        let body = mp3(5000);
        let url = serve(reply("200 OK", "audio/mpeg", &body));
        let mut seen = Vec::new();
        let record = runtime()
            .block_on(cache.download(track("a", "me", false), url, None, |p| seen.push(p.total)))
            .unwrap();

        assert_eq!(record.byte_size, 5000);
        assert_eq!(record.gain_db, Some(-6.5));
        assert_eq!(seen.first(), Some(&Some(5000)));
        let path = dir.0.join("offline_cache").join(&record.file_name);
        assert_eq!(fs::read(path).unwrap(), body);
        assert_eq!(part_files(&dir), 0);

        let reloaded = manager(&dir);
        assert_eq!(reloaded.list("me").len(), 1);
    }

    #[test]
    fn keeps_an_unreadable_index_aside() {
        let dir = TempDir::new();
        let folder = dir.0.join("offline_cache");
        fs::create_dir_all(&folder).unwrap();
        fs::write(folder.join("index.json"), b"[{\"id\": \"a\"").unwrap();

        let cache = manager(&dir);
        assert!(cache.list("me").is_empty());
        let url = serve(reply("200 OK", "audio/mpeg", &mp3(5000)));
        fetch(&cache, track("b", "me", false), url).unwrap();
        assert_eq!(manager(&dir).list("me").len(), 1);
        let kept = fs::read(folder.join("index.broken.json")).unwrap();
        assert_eq!(kept, b"[{\"id\": \"a\"");
    }

    #[cfg(windows)]
    #[test]
    fn a_locked_index_is_never_written_over() {
        use std::os::windows::fs::OpenOptionsExt;
        let dir = TempDir::new();
        let url = || serve(reply("200 OK", "audio/mpeg", &mp3(5000)));
        fetch(&manager(&dir), track("a", "me", false), url()).unwrap();
        let folder = dir.0.join("offline_cache");
        let index = folder.join("index.json");
        let before = fs::read(&index).unwrap();

        let lock = fs::OpenOptions::new().read(true).share_mode(0).open(&index).unwrap();
        let cache = manager(&dir);
        assert!(fetch(&cache, track("b", "me", false), url()).is_err());
        drop(lock);
        assert_eq!(fs::read(&index).unwrap(), before);
        fetch(&cache, track("b", "me", false), url()).unwrap();
        assert_eq!(fs::read(folder.join("index.broken.json")).unwrap(), before);
    }

    #[test]
    fn refuses_answers_that_are_not_audio() {
        let cases = [
            reply("200 OK", "application/json", b"{\"error\":\"nope\"}"),
            reply("200 OK", "text/html; charset=utf-8", b"<html>sign in</html>"),
            reply("200 OK", "audio/mpeg", b"<html>sign in</html>"),
            reply("200 OK", "application/octet-stream", b"not audio at all"),
            reply("206 Partial Content", "audio/mpeg", &mp3(64)),
            reply("404 Not Found", "audio/mpeg", &mp3(64)),
            reply("200 OK", "audio/mpeg", b""),
        ];
        for case in cases {
            let head = case.head.clone();
            let dir = TempDir::new();
            let cache = manager(&dir);
            let result = fetch(&cache, track("a", "me", false), serve(case));
            assert!(result.is_err(), "stored an answer with {head}");
            assert!(cache.list("me").is_empty());
            assert_eq!(part_files(&dir), 0);
        }
    }

    #[test]
    fn refuses_previews_and_cut_off_downloads() {
        let dir = TempDir::new();
        let cache = manager(&dir);

        let body = mp3(64);
        let preview = Reply {
            head: "HTTP/1.1 200 OK\r\nContent-Type: audio/mpeg\r\nX-Cadence-Preview: 1\r\nContent-Length: 64\r\n\r\n".into(),
            body: body.clone(),
            hold: Duration::ZERO,
        };
        assert!(fetch(&cache, track("a", "me", false), serve(preview))
            .unwrap_err()
            .contains("preview"));

        let cut = Reply {
            head: "HTTP/1.1 200 OK\r\nContent-Type: audio/mpeg\r\nContent-Length: 5000\r\nConnection: close\r\n\r\n".into(),
            body,
            hold: Duration::ZERO,
        };
        assert!(fetch(&cache, track("b", "me", false), serve(cut)).is_err());
        assert!(cache.list("me").is_empty());
        assert_eq!(part_files(&dir), 0);
    }

    #[test]
    fn gives_up_when_the_server_goes_silent() {
        let dir = TempDir::new();
        let cache = manager(&dir);
        let silent = Reply {
            head: "HTTP/1.1 200 OK\r\nContent-Type: audio/mpeg\r\nContent-Length: 9000\r\n\r\n".into(),
            body: mp3(100),
            hold: Duration::from_secs(5),
        };
        let started = Instant::now();
        let error = fetch(&cache, track("a", "me", false), serve(silent)).unwrap_err();
        assert!(error.contains("stopped sending"), "{error}");
        assert!(started.elapsed() < Duration::from_secs(4));
        assert_eq!(part_files(&dir), 0);
    }

    #[test]
    fn cancel_stops_the_transfer_and_leaves_nothing() {
        let dir = TempDir::new();
        let cache = Arc::new(
            CacheManager::with_read_timeout(dir.0.clone(), Duration::from_secs(10)).unwrap(),
        );
        let url = serve(Reply {
            head: "HTTP/1.1 200 OK\r\nContent-Type: audio/mpeg\r\nContent-Length: 9000\r\n\r\n".into(),
            body: mp3(100),
            hold: Duration::from_secs(5),
        });
        let canceller = cache.clone();
        thread::spawn(move || {
            thread::sleep(Duration::from_millis(300));
            canceller.cancel("a");
        });
        let started = Instant::now();
        let error = fetch(&cache, track("a", "me", false), url).unwrap_err();
        assert_eq!(error, CANCELLED);
        assert!(started.elapsed() < Duration::from_secs(4));
        assert!(cache.list("me").is_empty());
        assert_eq!(part_files(&dir), 0);
        assert!(lock(&cache.active).is_empty());
    }

    fn store(cache: &CacheManager, id: &str, owner: &str, automatic: bool, size: usize) {
        let url = serve(reply("200 OK", "audio/mpeg", &mp3(size)));
        fetch(cache, track(id, owner, automatic), url).unwrap();
    }

    fn ids(cache: &CacheManager, owner: &str) -> Vec<String> {
        let mut ids: Vec<String> = cache.list(owner).into_iter().map(|r| r.id).collect();
        ids.sort();
        ids
    }

    fn set_played(cache: &CacheManager, id: &str, at: u64) {
        let mut map = lock(&cache.entries);
        let record = map.get_mut(id).unwrap();
        record.saved_at = 0;
        record.last_played_at = at;
    }

    #[test]
    fn the_limit_removes_only_automatic_downloads_least_recently_played_first() {
        let dir = TempDir::new();
        let cache = manager(&dir);
        store(&cache, "asked", "me", false, 1000);
        store(&cache, "old", "me", true, 1000);
        store(&cache, "fresh", "me", true, 1000);
        set_played(&cache, "asked", 1);
        set_played(&cache, "old", 2);
        set_played(&cache, "fresh", 3);

        cache.set_limit(2500).unwrap();
        assert_eq!(ids(&cache, "me"), ["asked", "fresh"]);

        cache.set_limit(10).unwrap();
        assert_eq!(ids(&cache, "me"), ["asked"], "a requested file stays");
    }

    #[test]
    fn an_automatic_download_that_cannot_fit_is_refused() {
        let dir = TempDir::new();
        let cache = manager(&dir);
        store(&cache, "asked", "me", false, 1000);
        cache.set_limit(1500).unwrap();

        let url = serve(reply("200 OK", "audio/mpeg", &mp3(900)));
        let error = fetch(&cache, track("auto", "me", true), url).unwrap_err();
        assert!(error.contains("limit"), "{error}");

        // The listener's own request is still honoured.
        store(&cache, "wanted", "me", false, 900);
        assert_eq!(ids(&cache, "me"), ["asked", "wanted"]);
    }

    #[test]
    fn each_account_sees_its_own_files_and_old_ones_are_adopted_once() {
        let dir = TempDir::new();
        let root = dir.0.join("offline_cache");
        fs::create_dir_all(&root).unwrap();
        fs::write(root.join("legacy.mp3"), mp3(10)).unwrap();
        fs::write(root.join("half.part"), b"x").unwrap();
        fs::write(
            root.join("index.json"),
            r#"[{"id":"legacy","title":"t","artist":"a","album":"b","durationSec":1,"artworkUrl":null,"fileName":"legacy.mp3","mimeType":"audio/mpeg","byteSize":10,"savedAt":1}]"#,
        )
        .unwrap();

        let cache = manager(&dir);
        assert_eq!(part_files(&dir), 0, "interrupted downloads are cleared");
        assert_eq!(ids(&cache, "first"), ["legacy"]);
        assert!(ids(&cache, "second").is_empty());

        store(&cache, "mine", "second", false, 100);
        assert_eq!(ids(&cache, "second"), ["mine"]);
        assert_eq!(ids(&cache, "first"), ["legacy"]);

        // A shared file is kept until the last account lets go.
        let again = fetch(&cache, track("mine", "first", false), "http://127.0.0.1:1/".into());
        assert!(again.is_ok(), "no second transfer for a file that is here");
        let path = root.join(&cache.get("mine").unwrap().file_name);
        cache.clear("second").unwrap();
        assert!(path.exists());
        cache.clear("first").unwrap();
        assert!(!path.exists());
    }

    #[test]
    fn ids_that_sanitise_alike_get_separate_files() {
        assert_ne!(file_stem("a/b"), file_stem("a_b"));
        assert!(CacheManager::is_safe_file_name(&file_stem("../../etc")));
    }

    #[test]
    fn the_protocol_serves_ranges_by_id() {
        let dir = TempDir::new();
        let cache = manager(&dir);
        store(&cache, "disc:1", "me", false, 1000);

        let ask = |method: Method, range: Option<&str>| {
            let mut builder = Request::builder()
                .method(method)
                .uri("http://cadence-cache.localhost/disc%3A1");
            if let Some(range) = range {
                builder = builder.header(header::RANGE, range);
            }
            cache.serve_protocol_request(&builder.body(Vec::new()).unwrap())
        };

        let head = ask(Method::HEAD, None);
        assert_eq!(head.status(), StatusCode::OK);
        assert_eq!(head.headers()[header::CONTENT_LENGTH], "1000");

        let part = ask(Method::GET, Some("bytes=10-19"));
        assert_eq!(part.status(), StatusCode::PARTIAL_CONTENT);
        assert_eq!(part.headers()[header::CONTENT_RANGE], "bytes 10-19/1000");
        assert_eq!(part.body().len(), 10);

        let suffix = ask(Method::GET, Some("bytes=-4"));
        assert_eq!(suffix.headers()[header::CONTENT_RANGE], "bytes 996-999/1000");

        let beyond = ask(Method::GET, Some("bytes=5000-"));
        assert_eq!(beyond.status(), StatusCode::RANGE_NOT_SATISFIABLE);
    }
}
