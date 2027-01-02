mod cable;

use base64::engine::general_purpose::URL_SAFE_NO_PAD as B64URL;
use base64::Engine;
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::ffi::{c_char, c_void, CStr, CString};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use tokio::runtime::Runtime;
use tokio::task::AbortHandle;
use url::Url;

use crate::cable::{
    decode_ctap2_get_assertion_response, decode_ctap2_make_credential_response,
    encode_ctap2_get_assertion, encode_ctap2_make_credential, sha256, CableError, CableObserver,
    CableRequestKind, CableTunnel,
};

pub type LinoCableEventCallback = extern "C" fn(ctx: *mut c_void, event_json: *const c_char);

struct CallbackBox {
    cb: LinoCableEventCallback,
    ctx: usize,
}

unsafe impl Send for CallbackBox {}
unsafe impl Sync for CallbackBox {}

impl CallbackBox {
    fn emit(&self, event: &CableEvent) {
        if let Ok(json) = serde_json::to_string(event) {
            if let Ok(cstr) = CString::new(json) {
                (self.cb)(self.ctx as *mut c_void, cstr.as_ptr());
            }
        }
    }
}

struct FfiObserver {
    sink: Arc<CallbackBox>,
}

impl CableObserver for FfiObserver {
    fn on_qr(&self, uri: String) {
        self.sink.emit(&CableEvent::Qr { uri });
    }

    fn on_stage(&self, stage: &'static str) {
        self.sink.emit(&CableEvent::Status {
            stage: stage.to_string(),
        });
    }
}

#[derive(Debug, Serialize)]
#[serde(tag = "type", rename_all = "snake_case")]
enum CableEvent {
    Qr {
        uri: String,
    },
    Status {
        stage: String,
    },
    Result {
        ok: bool,
        id: String,
        #[serde(rename = "rawId")]
        raw_id: String,
        #[serde(rename = "clientDataJSON")]
        client_data_json: String,
        #[serde(rename = "attestationObject", skip_serializing_if = "Option::is_none")]
        attestation_object: Option<String>,
        #[serde(rename = "authenticatorData", skip_serializing_if = "Option::is_none")]
        authenticator_data: Option<String>,
        #[serde(rename = "publicKey", skip_serializing_if = "Option::is_none")]
        public_key: Option<String>,
        #[serde(rename = "publicKeyAlgorithm", skip_serializing_if = "Option::is_none")]
        public_key_algorithm: Option<i64>,
        #[serde(skip_serializing_if = "Option::is_none")]
        signature: Option<String>,
        #[serde(rename = "userHandle", skip_serializing_if = "Option::is_none")]
        user_handle: Option<String>,
        #[serde(skip_serializing_if = "Option::is_none")]
        transports: Option<Vec<String>>,
        #[serde(rename = "authenticatorAttachment")]
        authenticator_attachment: String,
    },
    Error {
        name: String,
        message: String,
        #[serde(
            rename = "bluetoothPermissionDenied",
            skip_serializing_if = "Option::is_none"
        )]
        bluetooth_permission_denied: Option<bool>,
    },
}

#[derive(Debug, Deserialize)]
struct CreateRequestInput {
    origin: String,
    #[serde(rename = "rpId")]
    rp_id: String,
    #[serde(rename = "rpName")]
    rp_name: Option<String>,
    challenge: String,
    #[serde(rename = "userId")]
    user_id: String,
    #[serde(rename = "userName")]
    user_name: String,
    #[serde(rename = "userDisplayName")]
    user_display_name: Option<String>,
    #[serde(rename = "pubKeyCredParams", default)]
    pub_key_cred_params: Vec<i64>,
    #[serde(rename = "excludeCredentialIds", default)]
    exclude_credential_ids: Vec<String>,
    #[serde(rename = "userVerification")]
    user_verification: Option<String>,
    #[serde(rename = "residentKey")]
    resident_key: Option<String>,
    #[serde(rename = "crossOrigin", default)]
    cross_origin: bool,
}

#[derive(Debug, Deserialize)]
struct GetRequestInput {
    origin: String,
    #[serde(rename = "rpId")]
    rp_id: String,
    challenge: String,
    #[serde(rename = "allowCredentialIds", default)]
    allow_credential_ids: Vec<String>,
    #[serde(rename = "userVerification")]
    user_verification: Option<String>,
    #[serde(rename = "crossOrigin", default)]
    cross_origin: bool,
}

/// W3C WebAuthn `CollectedClientData` — serialized cleanly with no trailing slash on `origin`,
/// explicit `crossOrigin`, and no null `tokenBinding`.
#[derive(Debug, Serialize)]
struct SpecClientData<'a> {
    #[serde(rename = "type")]
    type_: &'a str,
    challenge: &'a str,
    origin: &'a str,
    #[serde(rename = "crossOrigin")]
    cross_origin: bool,
}

static RUNTIME: OnceLock<Runtime> = OnceLock::new();
static NEXT_HANDLE: AtomicU64 = AtomicU64::new(1);
static SESSIONS: OnceLock<Mutex<HashMap<u64, AbortHandle>>> = OnceLock::new();

fn runtime() -> &'static Runtime {
    RUNTIME.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .expect("failed to initialize lino-cable tokio runtime")
    })
}

fn sessions() -> &'static Mutex<HashMap<u64, AbortHandle>> {
    SESSIONS.get_or_init(|| Mutex::new(HashMap::new()))
}

fn remove_session(handle: u64) {
    if let Ok(mut map) = sessions().lock() {
        map.remove(&handle);
    }
}

struct SessionGuard(u64);

impl Drop for SessionGuard {
    fn drop(&mut self) {
        remove_session(self.0);
    }
}

fn spawn_session<F>(future: F) -> u64
where
    F: std::future::Future<Output = ()> + Send + 'static,
{
    let handle = NEXT_HANDLE.fetch_add(1, Ordering::Relaxed);
    let rt = runtime();
    // Hold SESSIONS across spawn + insert so a fast-exiting task cannot
    // run remove_session(handle) before its AbortHandle is registered.
    let mut map = sessions().lock().unwrap_or_else(|e| e.into_inner());
    let task = rt.spawn(async move {
        let _guard = SessionGuard(handle);
        future.await;
    });
    map.insert(handle, task.abort_handle());
    handle
}

fn decode_b64url(s: &str) -> Result<Vec<u8>, String> {
    B64URL
        .decode(s.trim().trim_end_matches('='))
        .map_err(|e| format!("Invalid Base64URL: {e}"))
}

/// Normalizes and validates a WebAuthn origin to its exact HTML origin serialization
/// (`scheme://host[:non-default-port]`, strictly WITHOUT a trailing slash) and checks `rpId`.
fn validate_origin_and_rp_id(raw_origin: &str, rp_id: &str) -> Result<String, String> {
    let parsed = Url::parse(raw_origin).map_err(|e| format!("Invalid origin: {e}"))?;
    let scheme = parsed.scheme();
    let host = parsed
        .host_str()
        .ok_or_else(|| "Origin missing host".to_string())?
        .to_ascii_lowercase();

    let is_loopback = host == "localhost" || host == "127.0.0.1" || host == "[::1]";
    if scheme != "https" && !(scheme == "http" && is_loopback) {
        return Err("Passkeys require an https or localhost origin.".to_string());
    }

    let rp = rp_id.trim().to_ascii_lowercase();
    let bare_host = host.trim_start_matches('[').trim_end_matches(']');
    if rp.is_empty() || (rp != bare_host && !bare_host.ends_with(&format!(".{rp}"))) {
        return Err("Relying Party ID is not valid for origin.".to_string());
    }

    let serialized_origin = match parsed.port() {
        Some(port) => format!("{scheme}://{host}:{port}"),
        None => format!("{scheme}://{host}"),
    };
    Ok(serialized_origin)
}

fn build_client_data_json(
    ceremony_type: &str,
    challenge_b64url: &str,
    normalized_origin: &str,
    cross_origin: bool,
) -> Result<(Vec<u8>, [u8; 32]), String> {
    let challenge_clean = challenge_b64url.trim().trim_end_matches('=');
    // Verify challenge is valid Base64URL bytes before signing.
    decode_b64url(challenge_clean)?;

    let payload = SpecClientData {
        type_: ceremony_type,
        challenge: challenge_clean,
        origin: normalized_origin,
        cross_origin,
    };
    let json_bytes = serde_json::to_vec(&payload).map_err(|e| format!("ClientData JSON error: {e}"))?;
    let digest = sha256(&json_bytes);
    let mut hash = [0u8; 32];
    hash.copy_from_slice(&digest);
    Ok((json_bytes, hash))
}

fn map_error(err: CableError) -> CableEvent {
    match err {
        CableError::BluetoothPermissionDenied => CableEvent::Error {
            name: "NotAllowedError".to_string(),
            message: "Bluetooth permission is required to connect to your phone. Enable Bluetooth for Lino in System Settings > Privacy & Security > Bluetooth.".to_string(),
            bluetooth_permission_denied: Some(true),
        },
        CableError::NoBluetoothAdapter => CableEvent::Error {
            name: "NotAllowedError".to_string(),
            message: "No Bluetooth adapter is available on this Mac.".to_string(),
            bluetooth_permission_denied: None,
        },
        CableError::Cancelled => CableEvent::Error {
            name: "NotAllowedError".to_string(),
            message: "Passkey authentication was cancelled.".to_string(),
            bluetooth_permission_denied: None,
        },
        CableError::InvalidState(msg) => CableEvent::Error {
            name: "InvalidStateError".to_string(),
            message: msg,
            bluetooth_permission_denied: None,
        },
        CableError::Ctap { detail, .. } => CableEvent::Error {
            name: "NotAllowedError".to_string(),
            message: detail,
            bluetooth_permission_denied: None,
        },
        other => CableEvent::Error {
            name: "NotAllowedError".to_string(),
            message: format!("Phone passkey failed: {other:?}"),
            bluetooth_permission_denied: None,
        },
    }
}

#[no_mangle]
pub unsafe extern "C" fn lino_cable_start_make_credential(
    request_json: *const c_char,
    cb: LinoCableEventCallback,
    ctx: *mut c_void,
) -> u64 {
    if request_json.is_null() {
        return 0;
    }
    let sink = Arc::new(CallbackBox {
        cb,
        ctx: ctx as usize,
    });
    let json_str = match CStr::from_ptr(request_json).to_str() {
        Ok(s) => s.to_owned(),
        Err(_) => {
            sink.emit(&CableEvent::Error {
                name: "DataError".to_string(),
                message: "Invalid UTF-8 in passkey request.".to_string(),
                bluetooth_permission_denied: None,
            });
            return 0;
        }
    };

    let input: CreateRequestInput = match serde_json::from_str(&json_str) {
        Ok(v) => v,
        Err(e) => {
            sink.emit(&CableEvent::Error {
                name: "DataError".to_string(),
                message: format!("Malformed create request: {e}"),
                bluetooth_permission_denied: None,
            });
            return 0;
        }
    };

    let normalized_origin = match validate_origin_and_rp_id(&input.origin, &input.rp_id) {
        Ok(v) => v,
        Err(e) => {
            sink.emit(&CableEvent::Error {
                name: "SecurityError".to_string(),
                message: e,
                bluetooth_permission_denied: None,
            });
            return 0;
        }
    };

    let (client_data_json, client_data_hash) = match build_client_data_json(
        "webauthn.create",
        &input.challenge,
        &normalized_origin,
        input.cross_origin,
    ) {
        Ok(v) => v,
        Err(e) => {
            sink.emit(&CableEvent::Error {
                name: "DataError".to_string(),
                message: e,
                bluetooth_permission_denied: None,
            });
            return 0;
        }
    };

    let user_id = match decode_b64url(&input.user_id) {
        Ok(v) => v,
        Err(e) => {
            sink.emit(&CableEvent::Error {
                name: "DataError".to_string(),
                message: e,
                bluetooth_permission_denied: None,
            });
            return 0;
        }
    };

    let mut algs: Vec<i64> = input
        .pub_key_cred_params
        .iter()
        .copied()
        .filter(|alg| matches!(alg, -7 | -35 | -36 | -257 | -8))
        .collect();
    if algs.is_empty() {
        algs.extend_from_slice(&[-7, -257]);
    }

    let exclude_ids: Vec<Vec<u8>> = input
        .exclude_credential_ids
        .iter()
        .filter_map(|s| decode_b64url(s).ok())
        .collect();

    let discoverable = !matches!(input.resident_key.as_deref(), Some("discouraged"));
    let uv_discouraged = matches!(
        input.user_verification.as_deref().map(|s| s.to_ascii_lowercase()).as_deref(),
        Some("discouraged")
    );
    let rp_id = input.rp_id.trim().to_ascii_lowercase();
    let rp_name = input
        .rp_name
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| rp_id.clone());
    let user_name = input.user_name;
    let user_display_name = input
        .user_display_name
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| user_name.clone());

    spawn_session(async move {
        let observer = FfiObserver { sink: sink.clone() };
        let req_kind = CableRequestKind::MakeCredential { discoverable };

        let res = async {
            let mut tunnel = CableTunnel::connect_via_qr(req_kind, &observer).await?;
            let send_rk = discoverable && tunnel.info.supports_rk;
            let send_uv = !uv_discouraged && tunnel.info.supports_uv;
            let cmd = encode_ctap2_make_credential(
                &client_data_hash,
                &rp_id,
                &rp_name,
                &user_id,
                &user_name,
                &user_display_name,
                &algs,
                &exclude_ids,
                send_rk,
                send_uv,
            )?;
            let resp_bytes = tunnel.exchange_ctap2(&cmd, &observer).await?;
            let parsed = decode_ctap2_make_credential_response(&resp_bytes)?;
            Ok::<_, CableError>((parsed, tunnel.info.transports))
        }
        .await;

        match res {
            Ok((parsed, transports)) => {
                let raw_id_b64 = B64URL.encode(&parsed.raw_id);
                sink.emit(&CableEvent::Result {
                    ok: true,
                    id: raw_id_b64.clone(),
                    raw_id: raw_id_b64,
                    client_data_json: B64URL.encode(&client_data_json),
                    attestation_object: Some(B64URL.encode(&parsed.attestation_object)),
                    authenticator_data: Some(B64URL.encode(&parsed.authenticator_data)),
                    public_key: parsed.public_key_spki.as_ref().map(|k| B64URL.encode(k)),
                    public_key_algorithm: parsed.public_key_algorithm,
                    signature: None,
                    user_handle: None,
                    transports: Some(transports),
                    authenticator_attachment: "cross-platform".to_string(),
                });
            }
            Err(e) => sink.emit(&map_error(e)),
        }
    })
}

#[no_mangle]
pub unsafe extern "C" fn lino_cable_start_get_assertion(
    request_json: *const c_char,
    cb: LinoCableEventCallback,
    ctx: *mut c_void,
) -> u64 {
    if request_json.is_null() {
        return 0;
    }
    let sink = Arc::new(CallbackBox {
        cb,
        ctx: ctx as usize,
    });
    let json_str = match CStr::from_ptr(request_json).to_str() {
        Ok(s) => s.to_owned(),
        Err(_) => {
            sink.emit(&CableEvent::Error {
                name: "DataError".to_string(),
                message: "Invalid UTF-8 in passkey request.".to_string(),
                bluetooth_permission_denied: None,
            });
            return 0;
        }
    };

    let input: GetRequestInput = match serde_json::from_str(&json_str) {
        Ok(v) => v,
        Err(e) => {
            sink.emit(&CableEvent::Error {
                name: "DataError".to_string(),
                message: format!("Malformed get request: {e}"),
                bluetooth_permission_denied: None,
            });
            return 0;
        }
    };

    let normalized_origin = match validate_origin_and_rp_id(&input.origin, &input.rp_id) {
        Ok(v) => v,
        Err(e) => {
            sink.emit(&CableEvent::Error {
                name: "SecurityError".to_string(),
                message: e,
                bluetooth_permission_denied: None,
            });
            return 0;
        }
    };

    let (client_data_json, client_data_hash) = match build_client_data_json(
        "webauthn.get",
        &input.challenge,
        &normalized_origin,
        input.cross_origin,
    ) {
        Ok(v) => v,
        Err(e) => {
            sink.emit(&CableEvent::Error {
                name: "DataError".to_string(),
                message: e,
                bluetooth_permission_denied: None,
            });
            return 0;
        }
    };

    let allow_ids: Vec<Vec<u8>> = input
        .allow_credential_ids
        .iter()
        .filter_map(|s| decode_b64url(s).ok())
        .collect();

    let uv_discouraged = matches!(
        input.user_verification.as_deref().map(|s| s.to_ascii_lowercase()).as_deref(),
        Some("discouraged")
    );
    let rp_id = input.rp_id.trim().to_ascii_lowercase();

    spawn_session(async move {
        let observer = FfiObserver { sink: sink.clone() };

        let res = async {
            let mut tunnel = CableTunnel::connect_via_qr(CableRequestKind::GetAssertion, &observer).await?;
            let send_uv = !uv_discouraged && tunnel.info.supports_uv;
            let cmd = encode_ctap2_get_assertion(&rp_id, &client_data_hash, &allow_ids, send_uv)?;
            let resp_bytes = tunnel.exchange_ctap2(&cmd, &observer).await?;
            decode_ctap2_get_assertion_response(&resp_bytes, &allow_ids)
        }
        .await;

        match res {
            Ok(parsed) => {
                let raw_id_b64 = B64URL.encode(&parsed.raw_id);
                sink.emit(&CableEvent::Result {
                    ok: true,
                    id: raw_id_b64.clone(),
                    raw_id: raw_id_b64,
                    client_data_json: B64URL.encode(&client_data_json),
                    attestation_object: None,
                    authenticator_data: Some(B64URL.encode(&parsed.authenticator_data)),
                    public_key: None,
                    public_key_algorithm: None,
                    signature: Some(B64URL.encode(&parsed.signature)),
                    user_handle: parsed.user_handle.as_ref().map(|u| B64URL.encode(u)),
                    transports: None,
                    authenticator_attachment: "cross-platform".to_string(),
                });
            }
            Err(e) => sink.emit(&map_error(e)),
        }
    })
}

#[no_mangle]
pub extern "C" fn lino_cable_cancel(handle: u64) {
    if handle == 0 {
        return;
    }
    if let Ok(mut map) = sessions().lock() {
        if let Some(abort_handle) = map.remove(&handle) {
            abort_handle.abort();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::cable::{
        base10_encode, parse_post_handshake_info, tunnel_domain, Discovery,
    };
    use serde_cbor_2::{ser::to_vec_packed, Value};
    use std::collections::BTreeMap;

    #[test]
    fn client_data_json_has_no_trailing_slash_or_null_token_binding() {
        let origin = validate_origin_and_rp_id("https://accounts.google.com/", "google.com").unwrap();
        assert_eq!(origin, "https://accounts.google.com");

        let (bytes, hash) = build_client_data_json("webauthn.get", "AQIDBA", &origin, false).unwrap();
        let text = String::from_utf8(bytes.clone()).unwrap();
        assert_eq!(
            text,
            r#"{"type":"webauthn.get","challenge":"AQIDBA","origin":"https://accounts.google.com","crossOrigin":false}"#
        );
        assert!(!text.contains("tokenBinding"));
        assert!(!text.contains("google.com/"));
        assert_eq!(hash.as_slice(), sha256(&bytes).as_slice());

        // Non-default port preserved without trailing slash
        let local = validate_origin_and_rp_id("http://localhost:8080/login", "localhost").unwrap();
        assert_eq!(local, "http://localhost:8080");
        // Default port omitted
        let https_default = validate_origin_and_rp_id("https://github.com:443", "github.com").unwrap();
        assert_eq!(https_default, "https://github.com");
    }

    #[test]
    fn chromium_cable_discovery_and_domain_vectors() {
        assert_eq!(tunnel_domain(0).as_deref(), Some("cable.ua5v.com"));
        assert_eq!(tunnel_domain(1).as_deref(), Some("cable.auth.com"));
        assert_eq!(tunnel_domain(266).as_deref(), Some("cable.wufkweyy3uaxb.com"));
        assert_eq!(tunnel_domain(255), None);
        assert_eq!(base10_encode(&[0x61, 0x62, 0xff]), "16736865");

        // Known Chromium test vector from webauthn-authenticator-rs
        let qr_secret = [
            1, 254, 166, 247, 196, 128, 116, 147, 220, 37, 111, 158, 172, 247, 86, 201,
        ];
        let disco = Discovery::with_qr_secret(
            CableRequestKind::MakeCredential { discoverable: true },
            qr_secret,
        )
        .unwrap();
        let advert = [
            2, 125, 132, 237, 96, 118, 181, 94, 36, 124, 131, 15, 130, 149, 94, 77, 18, 110, 127,
            67,
        ];
        let eid = disco.decrypt_advert(&advert).unwrap().unwrap();
        assert_eq!(eid.tunnel_server_id, 0);
        assert_eq!(eid.routing_id, [2, 101, 85]);
        assert_eq!(
            eid.connect_uri(disco.derive_tunnel_id().unwrap())
                .unwrap()
                .to_string(),
            "wss://cable.ua5v.com/cable/connect/026555/367CBBF5F5085DF4098476AFE4B9B1D2"
        );
        assert!(disco.qr_uri().unwrap().starts_with("FIDO:/"));
    }

    #[test]
    fn get_assertion_extracts_user_handle_and_handles_omitted_credential() {
        // Case 1: Discoverable passkey with credential (0x01) + user.id (0x04)
        let resp_map = BTreeMap::from([
            (
                Value::Integer(1),
                Value::Map(BTreeMap::from([
                    (Value::Text("id".into()), Value::Bytes(vec![0xAA, 0xBB, 0xCC])),
                    (Value::Text("type".into()), Value::Text("public-key".into())),
                ])),
            ),
            (Value::Integer(2), Value::Bytes(vec![0x11; 37])),
            (Value::Integer(3), Value::Bytes(vec![0x22; 64])),
            (
                Value::Integer(4),
                Value::Map(BTreeMap::from([(
                    Value::Text("id".into()),
                    Value::Bytes(b"google-user-42".to_vec()),
                )])),
            ),
        ]);
        let cbor = to_vec_packed(&Value::Map(resp_map)).unwrap();
        let parsed = decode_ctap2_get_assertion_response(&cbor, &[]).unwrap();
        assert_eq!(parsed.raw_id, vec![0xAA, 0xBB, 0xCC]);
        assert_eq!(parsed.user_handle.as_deref(), Some(b"google-user-42".as_slice()));

        // Case 2: allowList of length 1 where authenticator omits 0x01 per CTAP2 §6.2.2
        let resp_no_cred = BTreeMap::from([
            (Value::Integer(2), Value::Bytes(vec![0x11; 37])),
            (Value::Integer(3), Value::Bytes(vec![0x33; 64])),
        ]);
        let cbor2 = to_vec_packed(&Value::Map(resp_no_cred)).unwrap();
        let allow = vec![vec![0xDE, 0xAD, 0xBE, 0xEF]];
        let parsed2 = decode_ctap2_get_assertion_response(&cbor2, &allow).unwrap();
        assert_eq!(parsed2.raw_id, vec![0xDE, 0xAD, 0xBE, 0xEF]);
        assert_eq!(parsed2.user_handle, None);
    }

    #[test]
    fn make_credential_parses_cred_id_spki_and_builds_clean_attestation_object() {
        let mut auth_data = vec![0u8; 32]; // rpIdHash
        auth_data.push(0x45); // UP | UV | AT
        auth_data.extend_from_slice(&[0, 0, 0, 0]); // signCount
        auth_data.extend_from_slice(&[0u8; 16]); // aaguid
        auth_data.extend_from_slice(&4u16.to_be_bytes()); // credIdLen = 4
        auth_data.extend_from_slice(&[0x01, 0x02, 0x03, 0x04]); // credId

        let cose_key = Value::Map(BTreeMap::from([
            (Value::Integer(1), Value::Integer(2)),   // EC2
            (Value::Integer(3), Value::Integer(-7)),  // ES256
            (Value::Integer(-1), Value::Integer(1)),  // P-256
            (Value::Integer(-2), Value::Bytes(vec![0x11; 32])),
            (Value::Integer(-3), Value::Bytes(vec![0x22; 32])),
        ]));
        auth_data.extend_from_slice(&to_vec_packed(&cose_key).unwrap());

        let resp_map = BTreeMap::from([
            (Value::Integer(1), Value::Text("none".into())),
            (Value::Integer(2), Value::Bytes(auth_data.clone())),
            (Value::Integer(3), Value::Map(BTreeMap::new())),
        ]);
        let cbor = to_vec_packed(&Value::Map(resp_map)).unwrap();
        let parsed = decode_ctap2_make_credential_response(&cbor).unwrap();

        assert_eq!(parsed.raw_id, vec![0x01, 0x02, 0x03, 0x04]);
        assert_eq!(parsed.public_key_algorithm, Some(-7));
        assert_eq!(parsed.public_key_spki.as_ref().map(|v| v.len()), Some(91));

        // Verify attestationObject only has fmt, attStmt, authData (no eppAtt/largeBlobKey nulls)
        let att_obj: BTreeMap<Value, Value> =
            serde_cbor_2::from_slice(&parsed.attestation_object).unwrap();
        assert_eq!(att_obj.len(), 3);
        assert!(att_obj.contains_key(&Value::Text("fmt".into())));
        assert!(att_obj.contains_key(&Value::Text("attStmt".into())));
        assert!(att_obj.contains_key(&Value::Text("authData".into())));
    }

    #[test]
    fn post_handshake_parses_ios_and_android_and_filters_legacy_cable_transport() {
        let android_hex = "a101585ca50182684649444f5f325f30684649444f5f325f3102826c6465766963655075624b65796370726603500000000000000000000000000000000004a262726bf5627576f50983656361626c656668796272696468696e7465726e616c";
        let info = parse_post_handshake_info(&hex::decode(android_hex).unwrap()).unwrap();
        assert!(info.supports_rk);
        assert!(info.supports_uv);
        assert_eq!(info.transports, vec!["hybrid", "internal"]);

        let ios_hex = "a101583aa40181684649444f5f325f300350f24a8e70d0d3f82c293732523cc4de5a04a262726bf5627576f5098268696e7465726e616c66687962726964";
        let ios_info = parse_post_handshake_info(&hex::decode(ios_hex).unwrap()).unwrap();
        assert!(ios_info.supports_rk);
        assert!(ios_info.supports_uv);
        assert_eq!(ios_info.transports, vec!["internal", "hybrid"]);
    }

    #[test]
    fn spawn_session_fast_exit_does_not_leak_abort_handles() {
        use std::sync::atomic::{AtomicUsize, Ordering as AtomicOrdering};
        use std::time::{Duration, Instant};

        let count = 200usize;
        let completed = Arc::new(AtomicUsize::new(0));
        let mut handles = Vec::with_capacity(count);

        for _ in 0..count {
            let done = completed.clone();
            handles.push(spawn_session(async move {
                done.fetch_add(1, AtomicOrdering::Release);
            }));
        }

        let deadline = Instant::now() + Duration::from_secs(5);
        while completed.load(AtomicOrdering::Acquire) < count
            || handles
                .iter()
                .any(|h| sessions().lock().unwrap().contains_key(h))
        {
            assert!(
                Instant::now() < deadline,
                "timed out waiting for fast-exiting sessions to drain from SESSIONS map"
            );
            std::thread::sleep(Duration::from_millis(5));
        }
    }
}
