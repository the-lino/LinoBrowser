//! Spec-compliant FIDO caBLE v2 / Hybrid Passkey initiator & CTAP2 client.
//!
//! Reference implementations:
//! - Chromium `device/fido/cable/v2_handshake.cc` and `fido_tunnel_device.cc`
//! - FIDO CTAP 2.1 / 2.2 Hybrid Transport specification

use std::collections::BTreeMap;
use std::fmt::Write as _;
use std::mem::size_of;
use std::time::{SystemTime, UNIX_EPOCH};

use btleplug::api::{bleuuid::uuid_from_u16, Central, CentralEvent, Manager as _, ScanFilter};
use btleplug::platform::Manager;
use crypto_glue::{
    aes256::Aes256Key,
    aes256cbc::{Aes256CbcDec, Aes256CbcIv, BlockModeDecrypt, KeyIvInit},
    aes256gcm::{Aes256Gcm, Aes256GcmNonce},
    block_padding::{
        array::{
            typenum::{U16, U32, U64, U96},
            Array,
        },
        NoPadding,
    },
    ecdh_p256::{self, EcdhP256EphemeralSecret, EcdhP256PublicKey},
    hkdf_s256::HkdfSha256,
    hmac_s256::{self, HmacSha256Key},
    rand::{self, Rng},
    s256::{Sha256, Sha256Output},
    traits::{AeadInOut, Digest, KeyInit, ToSec1Point as _, Zeroizing},
};
use futures::{SinkExt, StreamExt};
use serde_cbor_2::{ser::to_vec_packed, Value};
use tokio::net::TcpStream;
use tokio_tungstenite::{
    connect_async,
    tungstenite::{
        client::IntoClientRequest,
        http::{uri::Builder, HeaderValue, Uri},
        Message,
    },
    MaybeTlsStream, WebSocketStream,
};
use uuid::Uuid;

// MARK: - Error & Callback Types

#[derive(Debug)]
pub enum CableError {
    BluetoothPermissionDenied,
    NoBluetoothAdapter,
    Bluetooth(String),
    Cancelled,
    Closed,
    InvalidState(String),
    NotSupported(String),
    Ctap { code: u8, detail: String },
    Cbor(String),
    Crypto(String),
    Network(String),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CableRequestKind {
    GetAssertion,
    MakeCredential { discoverable: bool },
}

pub trait CableObserver: Send + Sync {
    fn on_qr(&self, uri: String);
    fn on_stage(&self, stage: &'static str);
}

// MARK: - Crypto Primitives

pub fn sha256(data: &[u8]) -> Sha256Output {
    let mut h = Sha256::new();
    h.update(data);
    h.finalize()
}

fn sha256_2(a: &[u8], b: &[u8]) -> Sha256Output {
    let mut h = Sha256::new();
    h.update(a);
    h.update(b);
    h.finalize()
}

fn hkdf_sha256(salt: &[u8], ikm: &[u8], info: Option<&[u8]>, out: &mut [u8]) -> Result<(), CableError> {
    let hk = HkdfSha256::new(Some(salt), ikm);
    hk.expand(info.unwrap_or(&[]), out)
        .map_err(|_| CableError::Crypto("HKDF expand failed".into()))
}

fn derive_value(purpose: u32, ikm: &[u8], salt: &[u8], out: &mut [u8]) -> Result<(), CableError> {
    let info = purpose.to_le_bytes();
    hkdf_sha256(salt, ikm, Some(&info), out)
}

fn decrypt_aes256_cbc_zero_iv(key: &[u8; 32], ciphertext: &[u8]) -> Result<Vec<u8>, CableError> {
    let aes_key: Aes256Key = Array::<u8, U32>::from(*key).into();
    let iv = Aes256CbcIv::default();
    Aes256CbcDec::new(&aes_key, &iv)
        .decrypt_padded_vec::<NoPadding>(ciphertext)
        .map_err(|_| CableError::Crypto("AES-CBC decrypt failed".into()))
}

// MARK: - Base10 (Chromium BytesToDigits)

const BASE10_CHUNK_BYTES: usize = 7;

pub fn base10_encode(input: &[u8]) -> String {
    let mut out = String::with_capacity(input.len().div_ceil(BASE10_CHUNK_BYTES) * 17);
    for chunk in input.chunks(BASE10_CHUNK_BYTES) {
        let width = match chunk.len() {
            7 => 17,
            6 => 15,
            5 => 13,
            4 => 10,
            3 => 8,
            2 => 5,
            1 => 3,
            _ => 0,
        };
        let mut buf = [0u8; 8];
        buf[..chunk.len()].copy_from_slice(chunk);
        let value = u64::from_le_bytes(buf);
        let _ = write!(out, "{value:0width$}");
    }
    out
}

// MARK: - Tunnel Domains

const ASSIGNED_DOMAINS: [&str; 2] = [
    "cable.ua5v.com", // Google
    "cable.auth.com", // Apple
];
const TUNNEL_SERVER_SALT: &[u8] = b"caBLEv2 tunnel server domain\0\0\0";
const TUNNEL_SERVER_TLDS: [&str; 4] = [".com", ".org", ".net", ".info"];
const BASE32_CHARS: &[u8] = b"abcdefghijklmnopqrstuvwxyz234567";

pub fn tunnel_domain(domain_id: u16) -> Option<String> {
    if domain_id < 256 {
        return ASSIGNED_DOMAINS.get(usize::from(domain_id)).map(|s| (*s).to_string());
    }
    let mut buf = TUNNEL_SERVER_SALT.to_vec();
    let offset = TUNNEL_SERVER_SALT.len() - 3;
    buf[offset..offset + 2].copy_from_slice(&domain_id.to_le_bytes());
    let digest = sha256(&buf);
    let mut result = u64::from_le_bytes(digest[..8].try_into().ok()?);
    let tld = TUNNEL_SERVER_TLDS[(result & 3) as usize];

    let mut host = String::from("cable.");
    result >>= 2;
    while result != 0 {
        host.push(char::from_u32(BASE32_CHARS[(result & 31) as usize].into())?);
        result >>= 5;
    }
    host.push_str(tld);
    Some(host)
}

// MARK: - Discovery, QR Code & BLE EID

const PURPOSE_EID_KEY: u32 = 1;
const PURPOSE_TUNNEL_ID: u32 = 2;
const PURPOSE_PSK: u32 = 3;

const FIDO_CABLE_SERVICE: Uuid = uuid_from_u16(0xfff9);
const GOOGLE_CABLE_SERVICE: Uuid = uuid_from_u16(0xfde2);

type EidKey = Zeroizing<Array<u8, U64>>;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DecryptedEid {
    pub raw_bytes: [u8; 16],
    pub nonce: [u8; 10],
    pub routing_id: [u8; 3],
    pub tunnel_server_id: u16,
}

impl DecryptedEid {
    pub fn connect_uri(&self, tunnel_id: [u8; 16]) -> Option<Uri> {
        let domain = tunnel_domain(self.tunnel_server_id)?;
        let routing = hex::encode_upper(self.routing_id);
        let tid = hex::encode_upper(tunnel_id);
        Builder::new()
            .scheme("wss")
            .authority(domain)
            .path_and_query(format!("/cable/connect/{routing}/{tid}"))
            .build()
            .ok()
    }
}

pub struct Discovery {
    request_kind: CableRequestKind,
    local_identity: EcdhP256EphemeralSecret,
    qr_secret: [u8; 16],
    eid_key: EidKey,
}

impl Discovery {
    pub fn new(request_kind: CableRequestKind) -> Result<Self, CableError> {
        let mut qr_secret = [0u8; 16];
        rand::rng().fill_bytes(&mut qr_secret);
        Self::with_qr_secret(request_kind, qr_secret)
    }

    pub fn with_qr_secret(request_kind: CableRequestKind, qr_secret: [u8; 16]) -> Result<Self, CableError> {
        let local_identity = ecdh_p256::new_secret();
        let mut eid_key = EidKey::default();
        derive_value(PURPOSE_EID_KEY, &qr_secret, &[], &mut eid_key)?;
        Ok(Self {
            request_kind,
            local_identity,
            qr_secret,
            eid_key,
        })
    }

    pub fn qr_uri(&self) -> Result<String, CableError> {
        let pub_compressed = self.local_identity.public_key().to_sec1_point(true).to_bytes().to_vec();
        let ts = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_secs();
        let (req_str, non_discoverable_mc) = match self.request_kind {
            CableRequestKind::GetAssertion => ("ga", false),
            CableRequestKind::MakeCredential { discoverable } => ("mc", !discoverable),
        };

        let mut map = BTreeMap::<u32, Value>::new();
        map.insert(0, Value::Bytes(pub_compressed));
        map.insert(1, Value::Bytes(self.qr_secret.to_vec()));
        map.insert(2, Value::Integer(ASSIGNED_DOMAINS.len() as i128));
        map.insert(3, Value::Integer(ts.into()));
        // Presence of key 4 signals caBLE v2.1 (even when false).
        map.insert(4, Value::Bool(false));
        map.insert(5, Value::Text(req_str.to_string()));
        if non_discoverable_mc {
            map.insert(6, Value::Bool(true));
        }

        let cbor = to_vec_packed(&map).map_err(|e| CableError::Cbor(e.to_string()))?;
        Ok(format!("FIDO:/{}", base10_encode(&cbor)))
    }

    pub fn decrypt_advert(&self, advert: &[u8]) -> Result<Option<DecryptedEid>, CableError> {
        if advert.len() != 20 {
            return Ok(None);
        }
        let mut enc_key = [0u8; 32];
        enc_key.copy_from_slice(&self.eid_key[..32]);
        let mut signing_key = HmacSha256Key::default();
        signing_key[..32].copy_from_slice(&self.eid_key[32..64]);

        let mac = hmac_s256::oneshot(&signing_key, &advert[..16]).into_bytes();
        if mac[..4] != advert[16..20] {
            return Ok(None);
        }

        let plaintext = decrypt_aes256_cbc_zero_iv(&enc_key, &advert[..16])?;
        if plaintext.len() != 16 || plaintext[0] != 0 {
            return Ok(None);
        }

        let mut raw_bytes = [0u8; 16];
        raw_bytes.copy_from_slice(&plaintext);
        let mut nonce = [0u8; 10];
        nonce.copy_from_slice(&plaintext[1..11]);
        let mut routing_id = [0u8; 3];
        routing_id.copy_from_slice(&plaintext[11..14]);
        let tunnel_server_id = u16::from_le_bytes([plaintext[14], plaintext[15]]);

        if tunnel_domain(tunnel_server_id).is_none() {
            return Ok(None);
        }
        Ok(Some(DecryptedEid {
            raw_bytes,
            nonce,
            routing_id,
            tunnel_server_id,
        }))
    }

    pub fn derive_tunnel_id(&self) -> Result<[u8; 16], CableError> {
        let mut tid = [0u8; 16];
        derive_value(PURPOSE_TUNNEL_ID, &self.qr_secret, &[], &mut tid)?;
        Ok(tid)
    }

    pub fn derive_psk(&self, eid: &DecryptedEid) -> Result<[u8; 32], CableError> {
        let mut psk = [0u8; 32];
        derive_value(PURPOSE_PSK, &self.qr_secret, &eid.raw_bytes, &mut psk)?;
        Ok(psk)
    }
}

async fn wait_for_ble_advert(discovery: &Discovery) -> Result<DecryptedEid, CableError> {
    let manager = Manager::new().await.map_err(map_btle_err)?;
    let adapters = manager.adapters().await.map_err(map_btle_err)?;
    let adapter = adapters.into_iter().next().ok_or(CableError::NoBluetoothAdapter)?;
    let mut events = adapter.events().await.map_err(map_btle_err)?;

    adapter
        .start_scan(ScanFilter {
            services: vec![FIDO_CABLE_SERVICE, GOOGLE_CABLE_SERVICE],
        })
        .await
        .map_err(map_btle_err)?;

    let mut matched = None;
    while let Some(event) = events.next().await {
        if let CentralEvent::ServiceDataAdvertisement { mut service_data, .. } = event {
            for svc in [FIDO_CABLE_SERVICE, GOOGLE_CABLE_SERVICE] {
                if let Some(payload) = service_data.remove(&svc) {
                    if let Some(eid) = discovery.decrypt_advert(&payload)? {
                        matched = Some(eid);
                        break;
                    }
                }
            }
            if matched.is_some() {
                break;
            }
        }
    }

    let _ = adapter.stop_scan().await;
    matched.ok_or(CableError::Closed)
}

fn map_btle_err(err: btleplug::Error) -> CableError {
    match err {
        btleplug::Error::PermissionDenied => CableError::BluetoothPermissionDenied,
        other => CableError::Bluetooth(other.to_string()),
    }
}

// MARK: - caBLE Noise (KNpsk0) & Crypter

const NOISE_KN_PROTOCOL: &[u8; 32] = b"Noise_KNpsk0_P256_AESGCM_SHA256\0";
const PADDING_MUL: usize = 32;
const OLD_AAD: [u8; 1] = [2];
const NEW_AAD: [u8; 0] = [];

#[derive(Copy, Clone, Debug, PartialEq, Eq)]
enum NonceType {
    Old,
    New,
    Handshake,
}

struct CipherState {
    n: u32,
    nonce_type: NonceType,
    padding: bool,
    k: Option<Aes256Key>,
}

impl CipherState {
    fn new(nonce_type: NonceType, padding: bool) -> Self {
        Self {
            n: 0,
            nonce_type,
            padding,
            k: None,
        }
    }

    fn init_key(&mut self, key: Aes256Key) {
        self.k = Some(key);
        self.n = 0;
    }

    fn construct_nonce(&self) -> Aes256GcmNonce {
        let mut nonce = Aes256GcmNonce::default();
        match self.nonce_type {
            NonceType::Old => nonce[..4].copy_from_slice(&self.n.to_le_bytes()),
            NonceType::New => {
                let start = size_of::<Aes256GcmNonce>() - 4;
                nonce[start..].copy_from_slice(&self.n.to_be_bytes());
            }
            NonceType::Handshake => nonce[..4].copy_from_slice(&self.n.to_be_bytes()),
        }
        nonce
    }

    fn encrypt(&mut self, pt: &[u8], aad: Option<&[u8]>) -> Result<Vec<u8>, CableError> {
        let Some(key) = self.k.as_ref() else {
            return Ok(pt.to_vec());
        };
        if self.n == u32::MAX {
            return Err(CableError::Crypto("nonce overflow".into()));
        }
        let aad = aad.unwrap_or(if self.nonce_type == NonceType::Old { &OLD_AAD } else { &NEW_AAD });
        let padded_len = if self.padding {
            (pt.len() + PADDING_MUL) & !(PADDING_MUL - 1)
        } else {
            pt.len()
        };

        let mut buf = vec![0u8; padded_len + 16];
        buf[..pt.len()].copy_from_slice(pt);
        if self.padding {
            buf[padded_len - 1] = (padded_len - pt.len() - 1) as u8;
        }

        let nonce = self.construct_nonce();
        self.n += 1;

        let cipher = Aes256Gcm::new(key);
        let tag = cipher
            .encrypt_inout_detached(&nonce, aad, (&mut buf[..padded_len]).into())
            .map_err(|_| CableError::Crypto("AEAD encrypt failed".into()))?;
        buf[padded_len..].copy_from_slice(&tag);
        Ok(buf)
    }

    fn decrypt(&mut self, buf: &mut [u8], aad: Option<&[u8]>) -> Result<usize, CableError> {
        let Some(key) = self.k.as_ref() else {
            return Ok(buf.len());
        };
        if self.n == u32::MAX {
            return Err(CableError::Crypto("nonce overflow".into()));
        }
        if buf.len() < 16 {
            return Err(CableError::Crypto("ciphertext too short".into()));
        }

        let aad = aad.unwrap_or(if self.nonce_type == NonceType::Old { &OLD_AAD } else { &NEW_AAD });
        let msg_len = buf.len() - 16;
        let (ct, tag_slice) = buf.split_at_mut(msg_len);
        let tag: &mut Array<u8, U16> = tag_slice
            .try_into()
            .map_err(|_| CableError::Crypto("invalid AEAD tag".into()))?;
        let nonce = self.construct_nonce();
        let cipher = Aes256Gcm::new(key);

        if cipher.decrypt_inout_detached(&nonce, aad, ct.into(), tag).is_err() {
            // Auto-switch from caBLE v2.0 (Old) to v2.1 (New) on first decrypted message.
            if self.nonce_type == NonceType::Old && self.n == 0 {
                self.nonce_type = NonceType::New;
                return self.decrypt(buf, None);
            }
            return Err(CableError::Crypto("AEAD decrypt failed".into()));
        }
        self.n += 1;

        if self.padding {
            if ct.is_empty() {
                return Err(CableError::Crypto("empty padded plaintext".into()));
            }
            // Per Chromium Crypter::Decrypt & CTAP 2.2 Hybrid spec, the final byte is
            // the number of preceding zero padding bytes (0..=255, total 1..=256 bytes).
            let padding_len = usize::from(*ct.last().unwrap()) + 1;
            if padding_len > ct.len() {
                return Err(CableError::Crypto("invalid caBLE padding length".into()));
            }
            Ok(ct.len() - padding_len)
        } else {
            Ok(ct.len())
        }
    }
}

pub struct Crypter {
    reader: CipherState,
    writer: CipherState,
}

impl Crypter {
    fn new(read_key: Aes256Key, write_key: Aes256Key) -> Self {
        let mut reader = CipherState::new(NonceType::Old, true);
        reader.init_key(read_key);
        let mut writer = CipherState::new(NonceType::Old, true);
        writer.init_key(write_key);
        Self { reader, writer }
    }

    pub fn encrypt(&mut self, pt: &[u8]) -> Result<Vec<u8>, CableError> {
        self.writer.encrypt(pt, None)
    }

    pub fn decrypt(&mut self, buf: &mut [u8]) -> Result<usize, CableError> {
        let len = self.reader.decrypt(buf, None)?;
        self.writer.nonce_type = self.reader.nonce_type;
        Ok(len)
    }
}

struct CableNoiseInitiator {
    ck: Zeroizing<Array<u8, U32>>,
    h: Sha256Output,
    cipher: CipherState,
    ephemeral: EcdhP256EphemeralSecret,
    local_identity: EcdhP256EphemeralSecret,
}

impl CableNoiseInitiator {
    fn build(
        local_identity: EcdhP256EphemeralSecret,
        psk: [u8; 32],
    ) -> Result<(Self, Vec<u8>), CableError> {
        let mut noise = Self {
            ck: Zeroizing::new((*NOISE_KN_PROTOCOL).into()),
            h: (*NOISE_KN_PROTOCOL).into(),
            cipher: CipherState::new(NonceType::Handshake, false),
            ephemeral: ecdh_p256::new_secret(),
            local_identity,
        };

        // KNpsk0 prologue for QR-initiated handshake: [1] || uncompressed local identity public key
        noise.mix_hash(&[1]);
        let id_point = noise.local_identity.public_key().to_sec1_point(false);
        noise.mix_hash(id_point.as_bytes());
        noise.mix_key_and_hash(&psk)?;

        let e_point = noise.ephemeral.public_key().to_sec1_point(false);
        let e_bytes = e_point.as_bytes();
        if e_bytes.len() != 65 {
            return Err(CableError::Crypto("unexpected P-256 point length".into()));
        }
        noise.mix_hash(e_bytes);
        noise.mix_key(e_bytes)?;

        let ct = noise.encrypt_and_hash(&[])?;
        let mut msg = Vec::with_capacity(65 + ct.len());
        msg.extend_from_slice(e_bytes);
        msg.extend_from_slice(&ct);
        Ok((noise, msg))
    }

    fn process_response(mut self, response: &[u8]) -> Result<Crypter, CableError> {
        if response.len() < 65 + 16 {
            return Err(CableError::Crypto("handshake response too short".into()));
        }
        let (peer_bytes, ct_slice) = response.split_at(65);
        let peer_pub = EcdhP256PublicKey::from_sec1_bytes(peer_bytes)
            .map_err(|_| CableError::Crypto("invalid peer P-256 public key".into()))?;

        let shared_ee = self.ephemeral.diffie_hellman(&peer_pub);
        self.mix_hash(peer_bytes);
        self.mix_key(peer_bytes)?;
        self.mix_key(shared_ee.raw_secret_bytes())?;

        let shared_se = self.local_identity.diffie_hellman(&peer_pub);
        self.mix_key(shared_se.raw_secret_bytes())?;

        let mut ct = Zeroizing::new(ct_slice.to_vec());
        let pt_len = self.decrypt_and_hash(&mut ct)?;
        if pt_len != 0 {
            return Err(CableError::Crypto("expected empty handshake payload".into()));
        }

        let mut out: Zeroizing<Array<u8, U64>> = Default::default();
        hkdf_sha256(&self.ck, &[], None, &mut out)?;
        let (write_key, read_key): (Array<u8, U32>, Array<u8, U32>) = out.split();
        Ok(Crypter::new(read_key.into(), write_key.into()))
    }

    fn mix_hash(&mut self, data: &[u8]) {
        self.h = sha256_2(&self.h, data);
    }

    fn mix_key(&mut self, ikm: &[u8]) -> Result<(), CableError> {
        let mut out: Zeroizing<Array<u8, U64>> = Default::default();
        hkdf_sha256(&self.ck, ikm, None, &mut out)?;
        let (ck, temp_k): (Array<u8, U32>, Array<u8, U32>) = out.split();
        self.ck.copy_from_slice(&ck);
        self.cipher.init_key(temp_k.into());
        Ok(())
    }

    fn mix_key_and_hash(&mut self, ikm: &[u8]) -> Result<(), CableError> {
        let mut out: Zeroizing<Array<u8, U96>> = Default::default();
        hkdf_sha256(&self.ck, ikm, None, &mut out)?;
        let (ck, rest): (Array<u8, U32>, Array<u8, U64>) = out.split();
        let (temp_h, temp_k): (Array<u8, U32>, Array<u8, U32>) = rest.split();
        self.ck.copy_from_slice(&ck);
        self.mix_hash(&temp_h);
        self.cipher.init_key(temp_k.into());
        Ok(())
    }

    fn encrypt_and_hash(&mut self, pt: &[u8]) -> Result<Vec<u8>, CableError> {
        let ct = self.cipher.encrypt(pt, Some(&self.h))?;
        self.mix_hash(&ct);
        Ok(ct)
    }

    fn decrypt_and_hash(&mut self, buf: &mut [u8]) -> Result<usize, CableError> {
        let next_h = sha256_2(&self.h, buf);
        let len = self.cipher.decrypt(buf, Some(&self.h))?;
        self.h = next_h;
        Ok(len)
    }
}

// MARK: - WebSocket Tunnel & Post-Handshake

#[derive(Debug, Default, Clone)]
pub struct AuthenticatorInfo {
    pub supports_uv: bool,
    pub supports_rk: bool,
    pub transports: Vec<String>,
}

pub struct CableTunnel {
    stream: WebSocketStream<MaybeTlsStream<TcpStream>>,
    crypter: Crypter,
    pub info: AuthenticatorInfo,
}

impl CableTunnel {
    pub async fn connect_via_qr(
        request_kind: CableRequestKind,
        observer: &dyn CableObserver,
    ) -> Result<Self, CableError> {
        let discovery = Discovery::new(request_kind)?;
        let qr = discovery.qr_uri()?;
        observer.on_qr(qr);

        let eid = wait_for_ble_advert(&discovery).await?;
        observer.on_stage("connected");

        let psk = discovery.derive_psk(&eid)?;
        let tunnel_id = discovery.derive_tunnel_id()?;
        let uri = eid
            .connect_uri(tunnel_id)
            .ok_or_else(|| CableError::NotSupported("unknown caBLE tunnel server".into()))?;

        observer.on_stage("connecting");
        let mut request = IntoClientRequest::into_client_request(&uri)
            .map_err(|e| CableError::Network(e.to_string()))?;
        let headers = request.headers_mut();
        headers.insert("Sec-WebSocket-Protocol", HeaderValue::from_static("fido.cable"));
        let origin_header = format!("wss://{}", uri.host().unwrap_or_default());
        headers.insert(
            "Origin",
            HeaderValue::from_str(&origin_header)
                .map_err(|e| CableError::Network(e.to_string()))?,
        );

        let (mut stream, _resp) = connect_async(request)
            .await
            .map_err(|e| CableError::Network(format!("tunnel connect failed: {e}")))?;

        observer.on_stage("handshaking");
        let (noise, init_msg) = CableNoiseInitiator::build(discovery.local_identity, psk)?;
        stream
            .send(Message::Binary(init_msg.into()))
            .await
            .map_err(|e| CableError::Network(e.to_string()))?;

        observer.on_stage("confirm_on_phone");
        let hs_resp = read_next_binary(&mut stream).await?;
        observer.on_stage("handshaking");
        let mut crypter = noise.process_response(&hs_resp)?;

        // Wait for encrypted post-handshake message (contains GetInfoResponse CBOR bytes).
        let phm_enc = read_next_binary(&mut stream).await?;
        let mut phm_buf = Zeroizing::new(phm_enc);
        let phm_len = crypter.decrypt(&mut phm_buf)?;
        let info = parse_post_handshake_info(&phm_buf[..phm_len])?;

        Ok(Self {
            stream,
            crypter,
            info,
        })
    }

    /// Sends a single CTAP2 command (`[cmd_byte, ...cbor_payload]`) and returns the raw CTAP2
    /// CBOR response payload (after validating the leading CTAP2 status byte is `0x00`).
    pub async fn exchange_ctap2(
        &mut self,
        ctap_command_bytes: &[u8],
        observer: &dyn CableObserver,
    ) -> Result<Vec<u8>, CableError> {
        // Protocol v1 frame: [CableFrameType::Ctap = 0x01, ...ctap_command_bytes]
        let mut frame = Vec::with_capacity(1 + ctap_command_bytes.len());
        frame.push(0x01);
        frame.extend_from_slice(ctap_command_bytes);

        let encrypted = self.crypter.encrypt(&frame)?;
        self.stream
            .send(Message::Binary(encrypted.into()))
            .await
            .map_err(|e| CableError::Network(e.to_string()))?;

        observer.on_stage("confirm_on_phone");

        let ctap_resp = loop {
            let raw = match read_next_binary(&mut self.stream).await {
                Ok(b) => b,
                Err(e) => {
                    self.shutdown().await;
                    return Err(e);
                }
            };
            let mut buf = Zeroizing::new(raw);
            let len = match self.crypter.decrypt(&mut buf) {
                Ok(n) => n,
                Err(e) => {
                    self.shutdown().await;
                    return Err(e);
                }
            };
            if len == 0 {
                continue;
            }
            match buf[0] {
                0x00 => {
                    // CableFrameType::Shutdown
                    let _ = self.stream.close(None).await;
                    return Err(CableError::Cancelled);
                }
                0x01 => {
                    // CableFrameType::Ctap
                    break buf[1..len].to_vec();
                }
                0x02 => {
                    // CableFrameType::Update (linking info) — ignore and keep waiting for CTAP.
                    continue;
                }
                _ => continue,
            }
        };

        self.shutdown().await;
        observer.on_stage("processing");

        if ctap_resp.is_empty() {
            return Err(CableError::Cbor("empty CTAP2 response".into()));
        }
        let status = ctap_resp[0];
        if status != 0x00 {
            return Err(map_ctap_status(status));
        }
        Ok(ctap_resp[1..].to_vec())
    }

    async fn shutdown(&mut self) {
        if let Ok(enc) = self.crypter.encrypt(&[0x00]) {
            let _ = self.stream.send(Message::Binary(enc.into())).await;
        }
        let _ = self.stream.close(None).await;
    }
}

async fn read_next_binary(
    stream: &mut WebSocketStream<MaybeTlsStream<TcpStream>>,
) -> Result<Vec<u8>, CableError> {
    while let Some(item) = stream.next().await {
        match item.map_err(|e| CableError::Network(e.to_string()))? {
            Message::Binary(bytes) => return Ok(bytes.to_vec()),
            Message::Ping(payload) => {
                let _ = stream.send(Message::Pong(payload)).await;
            }
            Message::Pong(_) => continue,
            Message::Close(_) => return Err(CableError::Closed),
            Message::Text(_) | Message::Frame(_) => continue,
        }
    }
    Err(CableError::Closed)
}

fn map_ctap_status(code: u8) -> CableError {
    match code {
        0x19 => CableError::InvalidState("A matching passkey already exists on your phone.".into()),
        0x27 | 0x2D => CableError::Cancelled,
        0x2E => CableError::Ctap {
            code,
            detail: "No matching passkey was found on your phone.".into(),
        },
        0x3A => CableError::Ctap {
            code,
            detail: "Phone passkey request timed out.".into(),
        },
        other => CableError::Ctap {
            code: other,
            detail: format!("Authenticator returned CTAP error 0x{other:02x}."),
        },
    }
}

pub fn parse_post_handshake_info(bytes: &[u8]) -> Result<AuthenticatorInfo, CableError> {
    let top: BTreeMap<Value, Value> =
        serde_cbor_2::from_slice(bytes).map_err(|e| CableError::Cbor(format!("post-handshake: {e}")))?;

    let info_bytes = match top.get(&Value::Integer(1)) {
        Some(Value::Bytes(b)) => b,
        _ => return Err(CableError::Cbor("missing GetInfo bytes in post-handshake".into())),
    };

    let info_map: BTreeMap<Value, Value> =
        serde_cbor_2::from_slice(info_bytes).map_err(|e| CableError::Cbor(format!("getInfo: {e}")))?;

    let mut supports_uv = false;
    let mut supports_rk = false;
    if let Some(Value::Map(opts)) = info_map.get(&Value::Integer(4)) {
        if let Some(Value::Bool(v)) = opts.get(&Value::Text("uv".into())) {
            supports_uv = *v;
        }
        if let Some(Value::Bool(v)) = opts.get(&Value::Text("rk".into())) {
            supports_rk = *v;
        }
    }

    let mut transports = Vec::new();
    if let Some(Value::Array(arr)) = info_map.get(&Value::Integer(9)) {
        for item in arr {
            if let Value::Text(t) = item {
                let norm = t.to_ascii_lowercase();
                if matches!(norm.as_str(), "hybrid" | "internal" | "usb" | "nfc" | "ble" | "smart-card")
                    && !transports.contains(&norm)
                {
                    transports.push(norm);
                }
            }
        }
    }
    if !transports.iter().any(|t| t == "hybrid") {
        transports.insert(0, "hybrid".to_string());
    }
    if !transports.iter().any(|t| t == "internal") {
        transports.push("internal".to_string());
    }

    Ok(AuthenticatorInfo {
        supports_uv,
        supports_rk,
        transports,
    })
}

// MARK: - CTAP2 MakeCredential & GetAssertion Encoding / Decoding

pub struct ParsedAssertion {
    pub raw_id: Vec<u8>,
    pub authenticator_data: Vec<u8>,
    pub signature: Vec<u8>,
    pub user_handle: Option<Vec<u8>>,
}

pub struct ParsedAttestation {
    pub raw_id: Vec<u8>,
    pub attestation_object: Vec<u8>,
    pub authenticator_data: Vec<u8>,
    pub public_key_spki: Option<Vec<u8>>,
    pub public_key_algorithm: Option<i64>,
}

pub fn encode_ctap2_get_assertion(
    rp_id: &str,
    client_data_hash: &[u8; 32],
    allow_credential_ids: &[Vec<u8>],
    send_uv_true: bool,
) -> Result<Vec<u8>, CableError> {
    let mut map = BTreeMap::<u32, Value>::new();
    map.insert(0x01, Value::Text(rp_id.to_string()));
    map.insert(0x02, Value::Bytes(client_data_hash.to_vec()));

    if !allow_credential_ids.is_empty() {
        let list = allow_credential_ids
            .iter()
            .map(|id| {
                Value::Map(BTreeMap::from([
                    (Value::Text("id".into()), Value::Bytes(id.clone())),
                    (Value::Text("type".into()), Value::Text("public-key".into())),
                ]))
            })
            .collect();
        map.insert(0x03, Value::Array(list));
    }

    if send_uv_true {
        map.insert(
            0x05,
            Value::Map(BTreeMap::from([(Value::Text("uv".into()), Value::Bool(true))])),
        );
    }

    let cbor = to_vec_packed(&map).map_err(|e| CableError::Cbor(e.to_string()))?;
    let mut out = Vec::with_capacity(1 + cbor.len());
    out.push(0x02); // authenticatorGetAssertion
    out.extend_from_slice(&cbor);
    Ok(out)
}

pub fn decode_ctap2_get_assertion_response(
    cbor_bytes: &[u8],
    allow_credential_ids: &[Vec<u8>],
) -> Result<ParsedAssertion, CableError> {
    let mut map: BTreeMap<Value, Value> =
        serde_cbor_2::from_slice(cbor_bytes).map_err(|e| CableError::Cbor(format!("getAssertion: {e}")))?;

    // Field 0x01: credential descriptor (optional when allowList has 1 credential per CTAP2 §6.2.2)
    let raw_id = match map.remove(&Value::Integer(1)) {
        Some(Value::Map(mut cred_map)) => match cred_map.remove(&Value::Text("id".into())) {
            Some(Value::Bytes(id)) if !id.is_empty() => id,
            _ => return Err(CableError::Cbor("missing credential.id in GetAssertionResponse".into())),
        },
        None if allow_credential_ids.len() == 1 => allow_credential_ids[0].clone(),
        _ => return Err(CableError::Cbor("missing credential in GetAssertionResponse".into())),
    };

    // Field 0x02: authData
    let authenticator_data = match map.remove(&Value::Integer(2)) {
        Some(Value::Bytes(b)) if !b.is_empty() => b,
        _ => return Err(CableError::Cbor("missing authData in GetAssertionResponse".into())),
    };

    // Field 0x03: signature
    let signature = match map.remove(&Value::Integer(3)) {
        Some(Value::Bytes(b)) if !b.is_empty() => b,
        _ => return Err(CableError::Cbor("missing signature in GetAssertionResponse".into())),
    };

    // Field 0x04: user (PublicKeyCredentialUserEntity -> extract user.id as userHandle!)
    let user_handle = match map.remove(&Value::Integer(4)) {
        Some(Value::Map(mut user_map)) => match user_map.remove(&Value::Text("id".into())) {
            Some(Value::Bytes(id)) if !id.is_empty() => Some(id),
            _ => None,
        },
        _ => None,
    };

    Ok(ParsedAssertion {
        raw_id,
        authenticator_data,
        signature,
        user_handle,
    })
}

#[allow(clippy::too_many_arguments)]
pub fn encode_ctap2_make_credential(
    client_data_hash: &[u8; 32],
    rp_id: &str,
    rp_name: &str,
    user_id: &[u8],
    user_name: &str,
    user_display_name: &str,
    pub_key_cred_algs: &[i64],
    exclude_credential_ids: &[Vec<u8>],
    send_rk_true: bool,
    send_uv_true: bool,
) -> Result<Vec<u8>, CableError> {
    let mut map = BTreeMap::<u32, Value>::new();
    map.insert(0x01, Value::Bytes(client_data_hash.to_vec()));

    map.insert(
        0x02,
        Value::Map(BTreeMap::from([
            (Value::Text("id".into()), Value::Text(rp_id.to_string())),
            (Value::Text("name".into()), Value::Text(rp_name.to_string())),
        ])),
    );

    map.insert(
        0x03,
        Value::Map(BTreeMap::from([
            (Value::Text("id".into()), Value::Bytes(user_id.to_vec())),
            (Value::Text("name".into()), Value::Text(user_name.to_string())),
            (
                Value::Text("displayName".into()),
                Value::Text(user_display_name.to_string()),
            ),
        ])),
    );

    let params = pub_key_cred_algs
        .iter()
        .map(|&alg| {
            Value::Map(BTreeMap::from([
                (Value::Text("alg".into()), Value::Integer(alg.into())),
                (Value::Text("type".into()), Value::Text("public-key".into())),
            ]))
        })
        .collect();
    map.insert(0x04, Value::Array(params));

    if !exclude_credential_ids.is_empty() {
        let list = exclude_credential_ids
            .iter()
            .map(|id| {
                Value::Map(BTreeMap::from([
                    (Value::Text("id".into()), Value::Bytes(id.clone())),
                    (Value::Text("type".into()), Value::Text("public-key".into())),
                ]))
            })
            .collect();
        map.insert(0x05, Value::Array(list));
    }

    let mut opts = BTreeMap::<Value, Value>::new();
    if send_rk_true {
        opts.insert(Value::Text("rk".into()), Value::Bool(true));
    }
    if send_uv_true {
        opts.insert(Value::Text("uv".into()), Value::Bool(true));
    }
    if !opts.is_empty() {
        map.insert(0x07, Value::Map(opts));
    }

    let cbor = to_vec_packed(&map).map_err(|e| CableError::Cbor(e.to_string()))?;
    let mut out = Vec::with_capacity(1 + cbor.len());
    out.push(0x01); // authenticatorMakeCredential
    out.extend_from_slice(&cbor);
    Ok(out)
}

pub fn decode_ctap2_make_credential_response(cbor_bytes: &[u8]) -> Result<ParsedAttestation, CableError> {
    let mut map: BTreeMap<Value, Value> =
        serde_cbor_2::from_slice(cbor_bytes).map_err(|e| CableError::Cbor(format!("makeCredential: {e}")))?;

    let fmt = match map.remove(&Value::Integer(1)) {
        Some(Value::Text(s)) if !s.is_empty() => s,
        _ => "none".to_string(),
    };
    let authenticator_data = match map.remove(&Value::Integer(2)) {
        Some(Value::Bytes(b)) if b.len() >= 55 => b,
        _ => return Err(CableError::Cbor("missing or truncated authData in MakeCredentialResponse".into())),
    };
    let att_stmt = map
        .remove(&Value::Integer(3))
        .unwrap_or_else(|| Value::Map(BTreeMap::new()));

    // Clean canonical WebAuthn attestationObject with ONLY fmt, attStmt, authData.
    let att_obj_map = BTreeMap::from([
        (Value::Text("fmt".into()), Value::Text(fmt)),
        (Value::Text("attStmt".into()), att_stmt),
        (Value::Text("authData".into()), Value::Bytes(authenticator_data.clone())),
    ]);
    let attestation_object =
        to_vec_packed(&Value::Map(att_obj_map)).map_err(|e| CableError::Cbor(e.to_string()))?;

    let (raw_id, public_key_algorithm, public_key_spki) = parse_attested_credential_data(&authenticator_data)?;

    Ok(ParsedAttestation {
        raw_id,
        attestation_object,
        authenticator_data,
        public_key_spki,
        public_key_algorithm,
    })
}

/// Parses credentialId, COSE algorithm, and optional DER SubjectPublicKeyInfo from WebAuthn authData.
pub fn parse_attested_credential_data(
    auth_data: &[u8],
) -> Result<(Vec<u8>, Option<i64>, Option<Vec<u8>>), CableError> {
    // rpIdHash (32) + flags (1) + signCount (4) + aaguid (16) + credIdLen (2) = 55 bytes
    if auth_data.len() < 55 || (auth_data[32] & 0x40) == 0 {
        return Err(CableError::Cbor("authData missing attestedCredentialData".into()));
    }
    let cred_len = u16::from_be_bytes([auth_data[53], auth_data[54]]) as usize;
    let cred_end = 55 + cred_len;
    if cred_len == 0 || cred_end > auth_data.len() {
        return Err(CableError::Cbor("invalid credentialId length in authData".into()));
    }
    let raw_id = auth_data[55..cred_end].to_vec();

    // Parse first CBOR item (COSE_Key) ignoring any trailing extensions CBOR.
    let mut de = serde_cbor_2::Deserializer::from_slice(&auth_data[cred_end..]);
    let cose_val: Option<Value> = serde::Deserialize::deserialize(&mut de).ok();

    let (alg, spki) = match cose_val {
        Some(Value::Map(cose_map)) => {
            let alg = match cose_map.get(&Value::Integer(3)) {
                Some(Value::Integer(a)) => i64::try_from(*a).ok(),
                _ => None,
            };
            let spki = cose_key_to_spki(&cose_map);
            (alg, spki)
        }
        _ => (None, None),
    };

    Ok((raw_id, alg, spki))
}

fn cose_key_to_spki(map: &BTreeMap<Value, Value>) -> Option<Vec<u8>> {
    let kty = match map.get(&Value::Integer(1))? {
        Value::Integer(v) => *v,
        _ => return None,
    };
    let crv = match map.get(&Value::Integer(-1))? {
        Value::Integer(v) => *v,
        _ => return None,
    };

    match (kty, crv) {
        // EC2 P-256 (ES256): fixed 26-byte DER SPKI header + 0x04 || x(32) || y(32)
        (2, 1) => {
            let (Value::Bytes(x), Value::Bytes(y)) =
                (map.get(&Value::Integer(-2))?, map.get(&Value::Integer(-3))?)
            else {
                return None;
            };
            if x.len() != 32 || y.len() != 32 {
                return None;
            }
            const P256_SPKI_HEADER: [u8; 26] = [
                0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01,
                0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00,
            ];
            let mut der = Vec::with_capacity(91);
            der.extend_from_slice(&P256_SPKI_HEADER);
            der.push(0x04);
            der.extend_from_slice(x);
            der.extend_from_slice(y);
            Some(der)
        }
        // OKP Ed25519 (EdDSA): fixed 12-byte DER SPKI header + pubkey(32)
        (1, 6) => {
            let Value::Bytes(x) = map.get(&Value::Integer(-2))? else {
                return None;
            };
            if x.len() != 32 {
                return None;
            }
            const ED25519_SPKI_HEADER: [u8; 12] = [
                0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00,
            ];
            let mut der = Vec::with_capacity(44);
            der.extend_from_slice(&ED25519_SPKI_HEADER);
            der.extend_from_slice(x);
            Some(der)
        }
        _ => None,
    }
}
