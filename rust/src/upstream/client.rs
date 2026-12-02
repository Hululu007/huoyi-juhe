//! Signed upstream requests with device-pool rotation.

use std::sync::Arc;
use std::time::Duration;

use crate::device::{Device, DevicePool};
use crate::sign::Manager;
use crate::upstream::http::{HttpTransport, TransportError};

pub const DEFAULT_USER_AGENT: &str = "com.dragon.read/66732 (Linux; U; Android 10; zh_CN; Pixel 4 XL; Build/QD1A.190821.007;tt-ok/3.12.13.4-tiktok)";

/// HTTP codes treated as device-auth failures.
///
/// Only statuses that reject the identity itself. Upstream business codes such
/// as 10001/10002 arrive in a 200 JSON body, never as an HTTP status, so they
/// must not be compared against one here.
fn is_auth_fail_status(status: u16) -> bool {
    matches!(status, 401 | 403)
}

/// Statuses that mean "try again later", not "this device is bad": an
/// overloaded server (429) or a transient server fault (5xx).
fn is_retryable_status(status: u16) -> bool {
    status == 429 || (500..=599).contains(&status)
}

/// Same-device retries for a transient failure (transport error, 429, 5xx).
const TRANSIENT_RETRIES: usize = 2;

/// First same-device backoff. Doubles per retry, capped at [RETRY_AFTER_CAP].
const TRANSIENT_BACKOFF: Duration = Duration::from_millis(200);

/// Upper bound for one retry delay, including a server `Retry-After` hint.
const RETRY_AFTER_CAP: Duration = Duration::from_secs(5);

/// Parses `Retry-After` as delta-seconds. The HTTP-date form is ignored (the
/// upstream always sends seconds) and the result is capped so a hostile or
/// misconfigured value cannot stall a request.
fn parse_retry_after(value: Option<&str>) -> Option<Duration> {
    let secs = value?.trim().parse::<u64>().ok()?;
    Some(Duration::from_secs(secs).min(RETRY_AFTER_CAP))
}

#[derive(Debug, Clone)]
pub enum ClientError {
    /// A definite auth rejection: triggers device replacement.
    DeviceFailed(String),
    /// A transient failure (transport error, 429, 5xx). It says nothing about
    /// the device, so it is retried on the same identity.
    Transient {
        message: String,
        retry_after: Option<Duration>,
    },
    Http(String),
    Other(String),
}

impl ClientError {
    pub fn is_device_failed(&self) -> bool {
        matches!(self, ClientError::DeviceFailed(_))
    }
}

impl std::fmt::Display for ClientError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            ClientError::DeviceFailed(m) => write!(f, "device failed: {m}"),
            ClientError::Transient { message, .. } => f.write_str(message),
            ClientError::Http(m) => f.write_str(m),
            ClientError::Other(m) => f.write_str(m),
        }
    }
}

impl std::error::Error for ClientError {}

/// Reuses a specific pooled device (identified by device_id) instead of drawing
/// the next one from the rotation.
#[derive(Debug, Clone)]
pub struct PinnedDevice {
    pub device_id: String,
}

/// One signed upstream call. `body = None` means GET.
#[derive(Debug, Clone, Default)]
pub struct UpstreamRequest {
    pub method: Option<String>,
    pub url: String,
    pub body: Option<Vec<u8>>,
    pub headers: Vec<(String, String)>,
    pub no_sign: bool,
    pub pin: Option<PinnedDevice>,
}

pub struct UpstreamClient {
    http: HttpTransport,
    sign: Manager,
    pool: Arc<DevicePool>,
    max_retries: usize,
    /// Offline test seam: when set, every absolute upstream URL has its origin
    /// (scheme://host[:port]) replaced by this one. Path and query - and
    /// therefore every signature input - are untouched, so a local mock server
    /// can answer real signed requests without touching the network.
    mock_origin: Option<String>,
}

impl UpstreamClient {
    pub fn new(pool: Arc<DevicePool>, sign: Manager) -> Result<Self, String> {
        Self::build(pool, sign, None)
    }

    /// Builds a client whose upstream calls are redirected to `origin`.
    pub fn with_mock_origin(
        pool: Arc<DevicePool>,
        sign: Manager,
        origin: impl Into<String>,
    ) -> Result<Self, String> {
        Self::build(pool, sign, Some(origin.into()))
    }

    fn build(
        pool: Arc<DevicePool>,
        sign: Manager,
        mock_origin: Option<String>,
    ) -> Result<Self, String> {
        Ok(UpstreamClient {
            http: HttpTransport::new(15)?,
            sign,
            pool,
            max_retries: 3,
            mock_origin,
        })
    }

    /// Applies the mock-origin rewrite, keeping path and query intact.
    /// Shared by the request path and the streaming video download, which
    /// bypasses `do_request` with its own client.
    pub(crate) fn effective_url(&self, url: &str) -> String {
        let Some(origin) = self.mock_origin.as_deref() else {
            return url.to_string();
        };
        match url::Url::parse(url) {
            Ok(parsed) => {
                let origin = origin.trim_end_matches('/');
                let mut out = format!("{origin}{}", parsed.path());
                if let Some(q) = parsed.query() {
                    out.push('?');
                    out.push_str(q);
                }
                out
            }
            Err(_) => url.to_string(),
        }
    }

    /// Performs a request with signature injection but no retry of any kind.
    ///
    /// Uncapped, so no API endpoint may use it: [UpstreamClient::do_request_capped]
    /// is the bounded variant every JSON/API call goes through.
    pub async fn do_request(
        &self,
        req: &UpstreamRequest,
    ) -> Result<(Vec<u8>, Vec<(String, String)>), ClientError> {
        self.do_resp(req, None, !req.no_sign).await
    }

    /// Capped variant of [UpstreamClient::do_request] for JSON/API calls.
    pub async fn do_request_capped(
        &self,
        req: &UpstreamRequest,
        body_limit: usize,
    ) -> Result<(Vec<u8>, Vec<(String, String)>), ClientError> {
        self.do_resp(req, Some(body_limit), !req.no_sign).await
    }

    async fn do_resp(
        &self,
        req: &UpstreamRequest,
        body_limit: Option<usize>,
        auth_is_device_failure: bool,
    ) -> Result<(Vec<u8>, Vec<(String, String)>), ClientError> {
        let target = self.effective_url(&req.url);
        let parsed =
            url::Url::parse(&target).map_err(|e| ClientError::Other(format!("parse url: {e}")))?;

        let method = match &req.method {
            Some(m) if !m.is_empty() => m.clone(),
            _ => {
                if req.body.is_some() {
                    "POST".to_string()
                } else {
                    "GET".to_string()
                }
            }
        };

        let mut headers: Vec<(String, String)> =
            vec![("User-Agent".to_string(), DEFAULT_USER_AGENT.to_string())];
        for (k, v) in &req.headers {
            headers.retain(|(hk, _)| !hk.eq_ignore_ascii_case(k));
            headers.push((k.clone(), v.clone()));
        }

        let query = parsed.query().unwrap_or("");
        if !req.no_sign {
            let sig = self.sign.generate_headers(query, req.body.as_deref());
            for (k, v) in sig {
                headers.retain(|(hk, _)| !hk.eq_ignore_ascii_case(&k));
                headers.push((k, v));
            }
        }

        let resp = self
            .http
            .request_with_limit(
                &method,
                &target,
                &headers,
                req.body.clone(),
                None,
                body_limit,
            )
            .await
            .map_err(|e| match e {
                // A connection reset or read timeout says nothing about the
                // device: retry it on the same identity instead of retiring a
                // pooled device over a network hiccup.
                TransportError::Network(m) => ClientError::Transient {
                    message: m,
                    retry_after: None,
                },
                // A local size limit is not a device fault: retiring the
                // device here would rotate identities over a response that was
                // merely too large.
                TransportError::TooLarge(m) => ClientError::Other(m),
            })?;

        if resp.status != 200 {
            if is_auth_fail_status(resp.status) && auth_is_device_failure {
                return Err(ClientError::DeviceFailed(format!("HTTP {}", resp.status)));
            }
            if is_retryable_status(resp.status) {
                return Err(ClientError::Transient {
                    message: format!("HTTP {}", resp.status),
                    retry_after: parse_retry_after(resp.header("retry-after")),
                });
            }
            return Err(ClientError::Http(format!("HTTP {}", resp.status)));
        }
        Ok((resp.body, resp.headers))
    }

    /// Runs one signed attempt, retrying transient failures (transport error,
    /// 429/5xx) on the same identity with a short backoff. A `Retry-After`
    /// hint is honoured up to [RETRY_AFTER_CAP].
    async fn do_resp_with_transient_retry(
        &self,
        mut request_for_attempt: impl FnMut() -> Result<UpstreamRequest, ClientError>,
        body_limit: Option<usize>,
        auth_is_device_failure: bool,
    ) -> Result<(Vec<u8>, Vec<(String, String)>), ClientError> {
        let mut attempt = 0;
        let mut delay = TRANSIENT_BACKOFF;
        loop {
            let req = request_for_attempt()?;
            match self.do_resp(&req, body_limit, auth_is_device_failure).await {
                Err(err @ ClientError::Transient { retry_after, .. })
                    if attempt < TRANSIENT_RETRIES =>
                {
                    if !super::budget::retry_pause(retry_after.unwrap_or(delay)).await {
                        return Err(err);
                    }
                    delay = (delay * 2).min(RETRY_AFTER_CAP);
                    attempt += 1;
                }
                result => return result,
            }
        }
    }

    /// Fetches a device, substitutes placeholders, signs, and retries with a
    /// fresh device only on device-class failures (definite auth rejections).
    /// Transient failures stay on the same device and get their own bounded
    /// retry budget.
    ///
    /// Uncapped: only the video download path uses this. API callers must
    /// use [UpstreamClient::do_with_device_capped].
    pub async fn do_with_device(
        &self,
        req: &UpstreamRequest,
    ) -> Result<(Vec<u8>, Device), ClientError> {
        self.do_with_device_inner(req, None).await
    }

    /// Capped variant of [UpstreamClient::do_with_device] for JSON/API calls.
    pub async fn do_with_device_capped(
        &self,
        req: &UpstreamRequest,
        body_limit: usize,
    ) -> Result<(Vec<u8>, Device), ClientError> {
        self.do_with_device_inner(req, Some(body_limit)).await
    }

    async fn do_with_device_inner(
        &self,
        req: &UpstreamRequest,
        body_limit: Option<usize>,
    ) -> Result<(Vec<u8>, Device), ClientError> {
        let mut last_err: Option<ClientError> = None;
        let mut pin = req.pin.clone();

        for _attempt in 0..self.max_retries {
            let mut next_pin = pin.clone();
            let dev = match &next_pin {
                Some(p) => match self.pool.get_by_id(&p.device_id).await {
                    Ok(d) => d,
                    Err(_) => {
                        // A pin miss (device rotated out) falls back to the
                        // pool rotation on the next attempt.
                        next_pin = None;
                        self.pool
                            .get()
                            .await
                            .map_err(|e| ClientError::Other(format!("get device: {e}")))?
                    }
                },
                None => self
                    .pool
                    .get()
                    .await
                    .map_err(|e| ClientError::Other(format!("get device: {e}")))?,
            };

            let mut attempt = req.clone();
            attempt.url = substitute_device(&req.url, &dev);
            attempt.pin = None;

            match self
                .do_resp_with_transient_retry(|| Ok(attempt.clone()), body_limit, !attempt.no_sign)
                .await
            {
                Ok((data, _)) => return Ok((data, dev)),
                Err(err) => {
                    last_err = Some(err.clone());
                    if err.is_device_failed() {
                        if super::budget::remaining().is_some_and(|left| left.is_zero()) {
                            return Err(err);
                        }
                        let _ = self.pool.replace_failed(&dev.device_id).await;
                        pin = None;
                        if !super::budget::retry_pause(Duration::from_millis(100)).await {
                            return Err(err);
                        }
                        continue;
                    }
                    return Err(err);
                }
            }
        }
        Err(ClientError::Other(format!(
            "device request failed after {} retries: {}",
            self.max_retries,
            last_err.map(|e| e.to_string()).unwrap_or_default()
        )))
    }

    /// Calls the v5 playback door with the exact gzip bytes it signs.
    ///
    /// The v5 signer owns every query/header field and the wire body hash, so
    /// this path deliberately bypasses generic signing. Transport/429/5xx
    /// retries stay on the same device; only HTTP 401/403 replace it.
    pub async fn v5_playback(&self, base: &str, body: &[u8]) -> Result<Vec<u8>, ClientError> {
        let mut last_err = None;

        for _ in 0..self.max_retries {
            let dev = self
                .pool
                .get()
                .await
                .map_err(|e| ClientError::Other(format!("get device: {e}")))?;

            let cdid = if dev.cdid.is_empty() {
                dev.openudid.as_str()
            } else {
                dev.cdid.as_str()
            };
            let identity = crate::sign::v5::V5Identity {
                device_id: &dev.device_id,
                install_id: &dev.install_id,
                cdid,
            };
            match self
                .do_resp_with_transient_retry(
                    || {
                        let signed = crate::sign::v5::sign_playback_v5(base, body, &identity)
                            .map_err(ClientError::Other)?;
                        Ok(UpstreamRequest {
                            method: Some("POST".to_string()),
                            url: signed.url,
                            body: Some(body.to_vec()),
                            headers: signed.headers,
                            no_sign: true,
                            pin: None,
                        })
                    },
                    Some(crate::upstream::http::API_BODY_LIMIT_BYTES),
                    true,
                )
                .await
            {
                Ok((data, _)) => return Ok(data),
                Err(err) => {
                    last_err = Some(err.clone());
                    if err.is_device_failed() {
                        if super::budget::remaining().is_some_and(|left| left.is_zero()) {
                            return Err(err);
                        }
                        let _ = self.pool.replace_failed(&dev.device_id).await;
                        if !super::budget::retry_pause(Duration::from_millis(100)).await {
                            return Err(err);
                        }
                        continue;
                    }
                    return Err(err);
                }
            }
        }

        Err(ClientError::Other(format!(
            "v5 playback failed after {} device attempts: {}",
            self.max_retries,
            last_err.map(|error| error.to_string()).unwrap_or_default()
        )))
    }
}

pub fn substitute_device(raw_url: &str, dev: &Device) -> String {
    let openudid = match dev.openudid.as_str() {
        "" => dev.device_id.as_str(),
        value => value,
    };

    // Each stage also expands later tokens introduced by an earlier value.
    [
        ("{device_id}", dev.device_id.as_str()),
        ("{install_id}", dev.install_id.as_str()),
        ("{secret_key}", dev.secret_key.as_str()),
        ("{cdid}", dev.cdid.as_str()),
        ("{openudid}", openudid),
    ]
    .into_iter()
    .fold(raw_url.to_owned(), |url, (token, value)| {
        url.replace(token, value)
    })
}

#[cfg(test)]
mod tests {
    use super::{parse_retry_after, substitute_device, RETRY_AFTER_CAP};
    use crate::device::Device;
    use std::time::Duration;

    fn pooled_device(openudid: &str) -> Device {
        Device {
            device_id: "pool-device".into(),
            install_id: "pool-install".into(),
            secret_key: "pool-secret".into(),
            platform: "android".to_string(),
            status: "active".to_string(),
            created_time: "2026-01-01 00:00:00".to_string(),
            last_used: "2026-01-01 00:00:00".to_string(),
            use_count: 0,
            cdid: "pool-cdid".into(),
            openudid: openudid.into(),
        }
    }

    #[test]
    fn expands_the_selected_identity_in_token_order() {
        let template = "https://example.invalid/?device_id={device_id}&iid={install_id}\
&key={secret_key}&cdid={cdid}&openudid={openudid}&again={openudid}&unknown={other}";

        let mut selected = pooled_device("pool-open");
        assert_eq!(
            substitute_device(template, &selected),
            "https://example.invalid/?device_id=pool-device&iid=pool-install\
&key=pool-secret&cdid=pool-cdid&openudid=pool-open&again=pool-open&unknown={other}"
        );

        // A value can introduce a later token; the next stage must expand it.
        selected.device_id = "{install_id}".into();
        selected.install_id = "{secret_key}".into();
        selected.secret_key = "{cdid}".into();
        selected.cdid = "{openudid}".into();

        assert_eq!(
            substitute_device(template, &selected),
            "https://example.invalid/?device_id=pool-open&iid=pool-open\
&key=pool-open&cdid=pool-open&openudid=pool-open&again=pool-open&unknown={other}"
        );

        // Tokens introduced by the final stage are not revisited.
        selected.openudid = "{device_id}".into();
        assert_eq!(
            substitute_device("{device_id}|{openudid}", &selected),
            "{device_id}|{device_id}"
        );
    }

    #[test]
    fn a_pool_entry_without_openudid_falls_back_to_its_own_device_id() {
        let mut legacy = pooled_device("");

        legacy.cdid.clear();

        assert_eq!(
            substitute_device("openudid={openudid}&cdid={cdid}", &legacy),
            "openudid=pool-device&cdid="
        );

        legacy.device_id = "{install_id}".into();

        assert_eq!(
            substitute_device("device_id={device_id}&openudid={openudid}", &legacy),
            "device_id=pool-install&openudid={install_id}"
        );
    }

    #[test]
    fn a_pool_entry_without_openudid_does_not_leak_another_devices_identifier() {
        let template = "device_id={device_id}&openudid={openudid}";

        let legacy = pooled_device("");

        let mut fresh = pooled_device("fresh-open");

        fresh.device_id = "fresh-device".into();

        assert_eq!(
            substitute_device(template, &fresh),
            "device_id=fresh-device&openudid=fresh-open"
        );

        assert_eq!(
            substitute_device(template, &legacy),
            "device_id=pool-device&openudid=pool-device"
        );
    }

    // `Retry-After` must shorten a backoff, never stall a request behind a
    // value a server (or a proxy) made up.
    #[test]
    fn retry_after_seconds_are_parsed_and_capped() {
        assert_eq!(parse_retry_after(Some("2")), Some(Duration::from_secs(2)));
        assert_eq!(parse_retry_after(Some(" 0 ")), Some(Duration::ZERO));
        assert_eq!(
            parse_retry_after(Some("3600")),
            Some(RETRY_AFTER_CAP),
            "an hour-long hint must be cut down to the cap"
        );
    }

    #[test]
    fn an_http_date_or_garbage_retry_after_is_ignored() {
        for raw in ["Wed, 21 Oct 2015 07:28:00 GMT", "-1", "1.5", "sometime"] {
            assert_eq!(parse_retry_after(Some(raw)), None, "{raw}");
        }
        assert_eq!(parse_retry_after(None), None);
    }
}
