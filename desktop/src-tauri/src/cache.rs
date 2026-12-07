use http::{header, Method, Request, Response, StatusCode};
use serde::{Deserialize, Serialize};
use std::cmp::Reverse;
use std::collections::HashMap;
use std::fs::{self, File};
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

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
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CacheStats {
    pub count: usize,
    pub total_bytes: u64,
    pub cache_dir: String,
}

pub struct CacheManager {
    root_dir: PathBuf,
    index_path: PathBuf,
    entries: Mutex<HashMap<String, CachedTrackRecord>>,
    http: reqwest::Client,
}

impl CacheManager {
    pub fn new(app_data_dir: PathBuf) -> Result<Self, String> {
        let root_dir = app_data_dir.join("offline_cache");
        fs::create_dir_all(&root_dir)
            .map_err(|e| format!("Failed to create offline cache dir: {e}"))?;
        let index_path = root_dir.join("index.json");

        let mut map = HashMap::new();
        if index_path.exists() {
            if let Ok(raw) = fs::read_to_string(&index_path) {
                if let Ok(list) = serde_json::from_str::<Vec<CachedTrackRecord>>(&raw) {
                    for rec in list {
                        if Self::is_safe_file_name(&rec.file_name)
                            && root_dir.join(&rec.file_name).exists()
                        {
                            map.insert(rec.id.clone(), rec);
                        }
                    }
                }
            }
        }

        let http = reqwest::Client::builder()
            .connect_timeout(Duration::from_secs(15))
            .timeout(Duration::from_secs(120))
            .build()
            .map_err(|e| format!("Failed to create HTTP client: {e}"))?;

        Ok(Self {
            root_dir,
            index_path,
            entries: Mutex::new(map),
            http,
        })
    }

    fn is_safe_file_name(name: &str) -> bool {
        !name.is_empty()
            && !name.contains("..")
            && Path::new(name).file_name().and_then(|n| n.to_str()) == Some(name)
    }

    fn lock_entries(&self) -> MutexGuard<'_, HashMap<String, CachedTrackRecord>> {
        self.entries.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn persist_index_locked(&self, map: &HashMap<String, CachedTrackRecord>) -> Result<(), String> {
        let mut records: Vec<&CachedTrackRecord> = map.values().collect();
        records.sort_by_key(|a| Reverse(a.saved_at));
        let json = serde_json::to_string_pretty(&records)
            .map_err(|e| format!("Failed to serialize cache index: {e}"))?;
        let tmp = self.root_dir.join("index.json.tmp");
        fs::write(&tmp, json).map_err(|e| format!("Failed to write cache index: {e}"))?;
        fs::rename(&tmp, &self.index_path)
            .map_err(|e| format!("Failed to finalize cache index: {e}"))?;
        Ok(())
    }

    pub fn list(&self) -> Vec<CachedTrackRecord> {
        let map = self.lock_entries();
        let mut out: Vec<CachedTrackRecord> = map.values().cloned().collect();
        out.sort_by_key(|a| Reverse(a.saved_at));
        out
    }

    pub fn stats(&self) -> CacheStats {
        let map = self.lock_entries();
        let total_bytes: u64 = map.values().map(|r| r.byte_size).sum();
        CacheStats {
            count: map.len(),
            total_bytes,
            cache_dir: self.root_dir.to_string_lossy().to_string(),
        }
    }

    pub fn get(&self, track_id: &str) -> Option<CachedTrackRecord> {
        let map = self.lock_entries();
        map.get(track_id).cloned()
    }

    pub async fn download(
        &self,
        track: CacheTrackInput,
        url: String,
        bearer_token: Option<String>,
    ) -> Result<CachedTrackRecord, String> {
        if let Some(existing) = self.get(&track.id) {
            if self.root_dir.join(&existing.file_name).exists() {
                return Ok(existing);
            }
        }

        let mut req = self.http.get(&url);
        if let Some(token) = bearer_token {
            if !token.is_empty() {
                req = req.bearer_auth(token);
            }
        }
        let resp = req
            .send()
            .await
            .map_err(|e| format!("Download failed: {e}"))?;
        if !resp.status().is_success() {
            return Err(format!("Server returned HTTP {}", resp.status()));
        }

        let mime_type = resp
            .headers()
            .get(reqwest::header::CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
            .map(|s| s.split(';').next().unwrap_or("audio/mpeg").trim().to_string())
            .unwrap_or_else(|| "audio/mpeg".to_string());

        let ext = match mime_type.as_str() {
            "audio/mp4" | "audio/x-m4a" | "audio/aac" => "m4a",
            "audio/flac" | "audio/x-flac" => "flac",
            "audio/ogg" | "application/ogg" => "ogg",
            "audio/wav" | "audio/x-wav" => "wav",
            "audio/webm" => "weba",
            _ => "mp3",
        };

        let safe_id: String = track
            .id
            .chars()
            .map(|c| {
                if c.is_ascii_alphanumeric() || c == '-' || c == '_' {
                    c
                } else {
                    '_'
                }
            })
            .collect();
        let safe_stem = if safe_id.is_empty() {
            "track".to_string()
        } else {
            safe_id
        };
        let file_name = format!("{safe_stem}.{ext}");
        let dest_path = self.root_dir.join(&file_name);
        let tmp_path = self.root_dir.join(format!("{file_name}.part"));

        let bytes = resp
            .bytes()
            .await
            .map_err(|e| format!("Failed reading stream body: {e}"))?;
        let byte_size = bytes.len() as u64;
        if byte_size == 0 {
            return Err("Downloaded empty audio stream".to_string());
        }

        {
            let mut f = File::create(&tmp_path)
                .map_err(|e| format!("Failed to create temp cache file: {e}"))?;
            f.write_all(&bytes)
                .map_err(|e| format!("Failed to write cache file: {e}"))?;
            f.flush()
                .map_err(|e| format!("Failed to flush cache file: {e}"))?;
        }
        if dest_path.exists() {
            let _ = fs::remove_file(&dest_path);
        }
        fs::rename(&tmp_path, &dest_path)
            .map_err(|e| format!("Failed to commit cache file: {e}"))?;

        let saved_at = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_secs();

        let record = CachedTrackRecord {
            id: track.id.clone(),
            title: track.title,
            artist: track.artist,
            album: track.album,
            duration_sec: track.duration_sec,
            artwork_url: track.artwork_url,
            file_name,
            mime_type,
            byte_size,
            saved_at,
        };

        let mut map = self.lock_entries();
        map.insert(record.id.clone(), record.clone());
        self.persist_index_locked(&map)?;
        Ok(record)
    }

    pub fn remove(&self, track_id: &str) -> Result<bool, String> {
        let mut map = self.lock_entries();
        if let Some(removed) = map.remove(track_id) {
            if Self::is_safe_file_name(&removed.file_name) {
                let path = self.root_dir.join(&removed.file_name);
                if path.exists() {
                    let _ = fs::remove_file(path);
                }
            }
            self.persist_index_locked(&map)?;
            return Ok(true);
        }
        Ok(false)
    }

    pub fn clear_all(&self) -> Result<(), String> {
        let mut map = self.lock_entries();
        for rec in map.values() {
            if Self::is_safe_file_name(&rec.file_name) {
                let path = self.root_dir.join(&rec.file_name);
                if path.exists() {
                    let _ = fs::remove_file(path);
                }
            }
        }
        map.clear();
        self.persist_index_locked(&map)?;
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

        let Some(rec) = self.get(&decoded_id) else {
            return Response::builder()
                .status(StatusCode::NOT_FOUND)
                .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, "*")
                .body(b"Track not cached".to_vec())
                .unwrap();
        };

        let file_path = self.root_dir.join(&rec.file_name);
        let Ok(mut file) = File::open(&file_path) else {
            return Response::builder()
                .status(StatusCode::NOT_FOUND)
                .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, "*")
                .body(b"Cached file missing".to_vec())
                .unwrap();
        };

        let Ok(meta) = file.metadata() else {
            return Response::builder()
                .status(StatusCode::INTERNAL_SERVER_ERROR)
                .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, "*")
                .body(Vec::new())
                .unwrap();
        };
        let total = meta.len();
        if total == 0 {
            return Response::builder()
                .status(StatusCode::NO_CONTENT)
                .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, "*")
                .body(Vec::new())
                .unwrap();
        }

        if req.method() == Method::HEAD {
            return Response::builder()
                .status(StatusCode::OK)
                .header(header::CONTENT_TYPE, &rec.mime_type)
                .header(header::ACCEPT_RANGES, "bytes")
                .header(header::CONTENT_LENGTH, total.to_string())
                .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, "*")
                .header(
                    header::ACCESS_CONTROL_EXPOSE_HEADERS,
                    "Content-Range, Accept-Ranges, Content-Length",
                )
                .body(Vec::new())
                .unwrap();
        }

        if let Some(range_val) = req.headers().get(header::RANGE).and_then(|v| v.to_str().ok()) {
            if let Some(spec) = range_val.strip_prefix("bytes=") {
                let first_spec = spec.split(',').next().unwrap_or("").trim();
                let mut parts = first_spec.splitn(2, '-');
                let start_part = parts.next().unwrap_or("").trim();
                let end_part = parts.next().unwrap_or("").trim();

                let start: u64 = if start_part.is_empty() {
                    let suffix = end_part.parse::<u64>().unwrap_or(0);
                    total.saturating_sub(suffix)
                } else {
                    start_part.parse::<u64>().unwrap_or(0)
                };

                let mut end: u64 = if start_part.is_empty() || end_part.is_empty() {
                    (start + 2 * 1024 * 1024 - 1).min(total - 1)
                } else {
                    end_part.parse::<u64>().unwrap_or(total - 1).min(total - 1)
                };

                if start >= total || start > end {
                    return Response::builder()
                        .status(StatusCode::RANGE_NOT_SATISFIABLE)
                        .header(header::CONTENT_RANGE, format!("bytes */{total}"))
                        .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, "*")
                        .body(Vec::new())
                        .unwrap();
                }

                end = end.min(total - 1);
                let len = (end - start + 1) as usize;
                let mut buf = vec![0u8; len];
                if file.seek(SeekFrom::Start(start)).is_err() || file.read_exact(&mut buf).is_err() {
                    return Response::builder()
                        .status(StatusCode::INTERNAL_SERVER_ERROR)
                        .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, "*")
                        .body(Vec::new())
                        .unwrap();
                }

                return Response::builder()
                    .status(StatusCode::PARTIAL_CONTENT)
                    .header(header::CONTENT_TYPE, &rec.mime_type)
                    .header(header::ACCEPT_RANGES, "bytes")
                    .header(header::CONTENT_RANGE, format!("bytes {start}-{end}/{total}"))
                    .header(header::CONTENT_LENGTH, len.to_string())
                    .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, "*")
                    .header(
                        header::ACCESS_CONTROL_EXPOSE_HEADERS,
                        "Content-Range, Accept-Ranges, Content-Length",
                    )
                    .body(buf)
                    .unwrap();
            }
        }

        let mut buf = Vec::with_capacity(total as usize);
        if file.read_to_end(&mut buf).is_err() {
            return Response::builder()
                .status(StatusCode::INTERNAL_SERVER_ERROR)
                .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, "*")
                .body(Vec::new())
                .unwrap();
        }

        Response::builder()
            .status(StatusCode::OK)
            .header(header::CONTENT_TYPE, &rec.mime_type)
            .header(header::ACCEPT_RANGES, "bytes")
            .header(header::CONTENT_LENGTH, total.to_string())
            .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, "*")
            .header(
                header::ACCESS_CONTROL_EXPOSE_HEADERS,
                "Content-Range, Accept-Ranges, Content-Length",
            )
            .body(buf)
            .unwrap()
    }
}

pub type SharedCache = Arc<CacheManager>;
