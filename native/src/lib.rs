//! Internet play for Cavern: carries the game's own ENet traffic through iroh,
//! which connects two computers by a key (hole punching, with a relay as fallback).
//! The game keeps talking ENet to 127.0.0.1; this tunnel does the rest.

use bytes::Bytes;
use godot::prelude::*;
use iroh::endpoint::{Connection, presets};
use iroh::{Endpoint, EndpointId, SecretKey};
use std::net::SocketAddr;
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tokio::net::UdpSocket;

const ALPN: &[u8] = b"cavern/tunnel/1";
const PREFIX: &str = "cavern:";
// Invite codes are three short words people can read out and type ("grape-otter-lunch", ~31 bits).
// The host's key is made from the words, so whoever has them finds the host. No server needed.
// Words: EFF short wordlist 1 (CC BY 3.0 US, https://www.eff.org/dice).
const WORDS: &str = include_str!("words.txt");
const CODE_WORDS: usize = 3;

fn words() -> Vec<&'static str> {
    WORDS.lines().filter(|w| !w.is_empty()).collect()
}

struct CavernNet;

#[gdextension]
unsafe impl ExtensionLibrary for CavernNet {}

#[derive(Default)]
struct Shared {
    state: &'static str, // idle, starting, online (host), connecting, ready (client), failed
    error: String,
    invite: String,
    conns: Vec<Connection>,
}

type State = Arc<Mutex<Shared>>;

fn set(st: &State, f: impl FnOnce(&mut Shared)) {
    if let Ok(mut s) = st.lock() {
        f(&mut s)
    }
}

/// Tunnel between this game and others over iroh. Poll `status()`; nothing calls back.
#[derive(GodotClass)]
#[class(base=RefCounted)]
pub struct IrohTunnel {
    rt: Option<tokio::runtime::Runtime>,
    st: State,
}

#[godot_api]
impl IRefCounted for IrohTunnel {
    fn init(_base: Base<RefCounted>) -> Self {
        Self { rt: None, st: Arc::new(Mutex::new(Shared { state: "idle", ..Default::default() })) }
    }
}

#[godot_api]
impl IrohTunnel {
    /// The host it names (endpoint id), or "" when the text is no invite code.
    #[func]
    fn parse_invite(text: GString) -> GString {
        GString::from(parse(&text.to_string()).map(|id| id.to_string()).unwrap_or_default().as_str())
    }

    /// Host: accept friends and pass their traffic to the ENet server on 127.0.0.1:`enet_port`.
    #[func]
    fn host(&mut self, enet_port: i64) -> bool {
        let st = self.st.clone();
        let Some(rt) = self.start() else { return false };
        let target: SocketAddr = ([127, 0, 0, 1], enet_port as u16).into();
        let code = new_code();
        rt.spawn(async move {
            if let Err(e) = run_host(st.clone(), target, code).await {
                set(&st, |s| fail(s, e));
            }
        });
        true
    }

    /// Join: returns the local port to point ENet at (127.0.0.1), or 0 for a bad invite.
    /// Wait for status().state == "ready" before connecting ENet.
    #[func]
    fn join(&mut self, invite: GString) -> i64 {
        let Some(id) = parse(&invite.to_string()) else { return 0 };
        let Ok(sock) = std::net::UdpSocket::bind("127.0.0.1:0") else { return 0 };
        let port = sock.local_addr().map(|a| a.port()).unwrap_or(0);
        let _ = sock.set_nonblocking(true);
        let st = self.st.clone();
        let Some(rt) = self.start() else { return 0 };
        rt.spawn(async move {
            let res = async {
                let sock = UdpSocket::from_std(sock).map_err(|e| e.to_string())?;
                run_join(st.clone(), id, sock).await
            };
            if let Err(e) = res.await {
                set(&st, |s| fail(s, e));
            }
        });
        port as i64
    }

    /// The invite code friends type to join, like K7MX-P3QR ("" until online).
    #[func]
    fn invite(&self) -> GString {
        GString::from(self.st.lock().map(|s| s.invite.clone()).unwrap_or_default().as_str())
    }

    /// {state, error, peers, direct, rtt_ms}. direct: every friend is connected without a relay.
    #[func]
    fn status(&self) -> Dictionary<GString, Variant> {
        let mut d = Dictionary::new();
        let Ok(mut s) = self.st.lock() else { return d };
        s.conns.retain(|c| c.close_reason().is_none());
        let (mut direct, mut rtt) = (!s.conns.is_empty(), 0i64);
        for c in &s.conns {
            for p in c.paths().iter() {
                if p.is_selected() {
                    direct &= p.is_ip();
                    rtt = rtt.max(p.rtt().as_millis() as i64);
                }
            }
        }
        d.set("state", s.state);
        d.set("error", s.error.as_str());
        d.set("peers", s.conns.len() as i64);
        d.set("direct", direct);
        d.set("rtt_ms", rtt);
        d
    }

    #[func]
    fn stop(&mut self) {
        if let Ok(mut s) = self.st.lock() {
            for c in s.conns.drain(..) {
                c.close(0u32.into(), b"bye");
            }
            s.state = "idle";
        }
        if let Some(rt) = self.rt.take() {
            rt.shutdown_background();
        }
    }

    fn start(&mut self) -> Option<&tokio::runtime::Runtime> {
        self.stop();
        set(&self.st, |s| {
            *s = Shared { state: "starting", ..Default::default() };
        });
        let rt = tokio::runtime::Builder::new_multi_thread().worker_threads(2).enable_all().build();
        match rt {
            Ok(rt) => {
                self.rt = Some(rt);
                self.rt.as_ref()
            }
            Err(e) => {
                set(&self.st, |s| fail(s, e.to_string()));
                None
            }
        }
    }
}

impl Drop for IrohTunnel {
    fn drop(&mut self) {
        self.stop();
    }
}

fn fail(s: &mut Shared, e: String) {
    s.state = "failed";
    s.error = e;
}

fn new_code() -> String {
    let w = words();
    let r = SecretKey::generate().to_bytes(); // 32 random bytes
    (0..CODE_WORDS)
        .map(|i| w[u16::from_le_bytes([r[2 * i], r[2 * i + 1]]) as usize % w.len()])
        .collect::<Vec<_>>()
        .join("-")
}

fn code_key(code: &str) -> SecretKey {
    let h = blake3::derive_key("cavern invite words v1", code.as_bytes());
    SecretKey::from_bytes(&h)
}

/// "Grape otter, lunch" -> "grape-otter-lunch"; None when it isn't a code (an address, a name).
fn norm_code(text: &str) -> Option<String> {
    let w = words();
    let t = text.to_lowercase();
    let parts: Vec<&str> = t.split(|c: char| !c.is_ascii_alphabetic()).filter(|p| !p.is_empty()).collect();
    (parts.len() == CODE_WORDS && parts.iter().all(|p| w.contains(p))).then(|| parts.join("-"))
}

fn parse(text: &str) -> Option<EndpointId> {
    if let Some(c) = norm_code(text) {
        return Some(code_key(&c).public());
    }
    // the long form: cavern:<64 hex>, found anywhere in pasted text
    let t = text.trim();
    let t = t.find(PREFIX).map(|i| &t[i + PREFIX.len()..]).unwrap_or(t);
    let hex: String = t.chars().skip_while(|c| !c.is_ascii_hexdigit()).take_while(|c| c.is_ascii_hexdigit()).collect();
    if hex.len() != 64 {
        return None;
    }
    hex.parse().ok()
}

async fn endpoint(key: Option<SecretKey>) -> Result<Endpoint, String> {
    let mut b = Endpoint::builder(presets::N0).alpns(vec![ALPN.to_vec()]).proxy_from_env();
    if let Some(k) = key {
        b = b.secret_key(k);
    }
    // Networks that inspect TLS (company proxies) need their own root certificate.
    let extra = std::env::var("CAVERN_EXTRA_CA").or_else(|_| std::env::var("SSL_CERT_FILE"));
    if let Ok(f) = extra {
        use rustls_pki_types::{CertificateDer, pem::PemObject};
        if let Ok(it) = CertificateDer::pem_file_iter(f) {
            let roots: Vec<CertificateDer<'static>> = it.filter_map(|c| c.ok()).collect();
            b = b.ca_tls_config(iroh_relay::tls::CaTlsConfig::embedded().with_extra_roots(roots));
        }
    }
    if std::env::var("CAVERN_RELAY_ONLY").is_ok() {
        b = b.clear_ip_transports(); // testing: force traffic through the relay
    }
    let ep = b.bind().await.map_err(|e| format!("network: {e}"))?;
    tokio::time::timeout(Duration::from_secs(25), ep.online())
        .await
        .map_err(|_| "Could not reach the internet".to_string())?;
    Ok(ep)
}

async fn run_host(st: State, target: SocketAddr, code: String) -> Result<(), String> {
    let ep = endpoint(Some(code_key(&code))).await?;
    set(&st, |s| {
        s.invite = code;
        s.state = "online";
    });
    while let Some(inc) = ep.accept().await {
        let st = st.clone();
        tokio::spawn(async move {
            let Ok(conn) = (match inc.accept() {
                Ok(c) => c.await.map_err(|e| e.to_string()),
                Err(e) => Err(e.to_string()),
            }) else {
                return;
            };
            // One local socket per friend, so the ENet server sees each as its own peer.
            let Ok(sock) = UdpSocket::bind("127.0.0.1:0").await else { return };
            if sock.connect(target).await.is_err() {
                return;
            }
            set(&st, |s| s.conns.push(conn.clone()));
            pump(conn, Arc::new(sock), None).await;
        });
    }
    Ok(())
}

async fn run_join(st: State, id: EndpointId, sock: UdpSocket) -> Result<(), String> {
    set(&st, |s| s.state = "connecting");
    let ep = endpoint(None).await?;
    let conn = tokio::time::timeout(Duration::from_secs(30), ep.connect(id, ALPN))
        .await
        .map_err(|_| "No answer from that game".to_string())?
        .map_err(|e| format!("Could not reach that game ({e})"))?;
    set(&st, |s| {
        s.conns.push(conn.clone());
        s.state = "ready";
    });
    let sock = Arc::new(sock);
    // ENet's address is learned from its first packet.
    let mut buf = vec![0u8; 65536];
    let (n, from) = sock.recv_from(&mut buf).await.map_err(|e| e.to_string())?;
    send(&conn, &buf[..n]).await;
    pump(conn.clone(), sock, Some(from)).await;
    let _ = ep; // keep the endpoint alive while pumping
    set(&st, |s| {
        if s.state == "ready" {
            fail(s, "Host left".into())
        }
    });
    Ok(())
}

/// Packets that fit go as QUIC datagrams (unreliable, like UDP); bigger ones on a one-shot stream.
async fn send(conn: &Connection, data: &[u8]) {
    if conn.max_datagram_size().is_some_and(|m| data.len() <= m) {
        let _ = conn.send_datagram(Bytes::copy_from_slice(data));
        return;
    }
    let conn = conn.clone();
    let data = data.to_vec();
    tokio::spawn(async move {
        if let Ok(mut s) = conn.open_uni().await {
            let _ = s.write_all(&data).await;
            let _ = s.finish();
        }
    });
}

async fn reply(sock: &UdpSocket, to: Option<SocketAddr>, data: &[u8]) {
    let _ = match to {
        Some(a) => sock.send_to(data, a).await,
        None => sock.send(data).await,
    };
}

async fn pump(conn: Connection, sock: Arc<UdpSocket>, to: Option<SocketAddr>) {
    let up = {
        let (conn, sock) = (conn.clone(), sock.clone());
        async move {
            let mut buf = vec![0u8; 65536];
            while let Ok(n) = sock.recv(&mut buf).await.or_else(|e| {
                // A closed local port answers with an error on some systems: keep going.
                if e.kind() == std::io::ErrorKind::ConnectionReset { Ok(0) } else { Err(e) }
            }) {
                if n > 0 {
                    send(&conn, &buf[..n]).await;
                }
            }
        }
    };
    let down = {
        let (conn, sock) = (conn.clone(), sock.clone());
        async move {
            while let Ok(d) = conn.read_datagram().await {
                reply(&sock, to, &d).await;
            }
        }
    };
    let streams = {
        let (conn, sock) = (conn.clone(), sock.clone());
        async move {
            while let Ok(mut r) = conn.accept_uni().await {
                let sock = sock.clone();
                tokio::spawn(async move {
                    if let Ok(d) = r.read_to_end(65536).await {
                        reply(&sock, to, &d).await;
                    }
                });
            }
        }
    };
    tokio::select! {
        _ = up => {},
        _ = down => {},
        _ = streams => {},
    }
    conn.close(0u32.into(), b"bye");
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn codes() {
        assert_eq!(words().len(), 1295);
        let c = new_code();
        assert_eq!(c.split('-').count(), 3);
        let id = code_key(&c).public();
        assert_eq!(parse(&c.to_uppercase().replace('-', " ")), Some(id));
        assert_eq!(parse(&format!("  {}  ", c.replace('-', ", "))), Some(id));
        assert_eq!(parse("192.168.1.20"), None);
        assert_eq!(parse("localhost"), None);
        assert_eq!(parse("my-home-pc"), None);
        assert_ne!(new_code(), new_code());
    }
}
