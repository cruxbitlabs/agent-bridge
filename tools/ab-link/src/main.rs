// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (C) 2026 Cruxbit Labs
//! ab-link: agent-bridge's off-LAN path, a spike (docs/protocol.md, "Off the LAN").
//!
//! SSH stays the trust layer: this only carries SSH's already-encrypted bytes between two machines that may be behind
//! NATs, dialled by key instead of by address (iroh: QUIC, hole punching, a relay when that fails).
//!
//!   ab-link id                                      this machine's endpoint id (the key is made on first use)
//!   ab-link listen --allow <id>[,<id>...] [--to 127.0.0.1:22] [--relay n0|none] [--port <udp port>]
//!   ab-link dial <id> [--relay n0|none] [--addr <ip:port>]...    (an SSH ProxyCommand: stdin/stdout)
//!
//! The accepting side takes a connection only from an endpoint id on its allowlist (iroh authenticates that id in
//! the handshake, so it can't be borrowed), and only then opens the local SSH port: anything else is closed before
//! a byte reaches sshd. `--relay none` uses no n0 service at all (no relay, no address lookup): dial then needs
//! `--addr`. `--relay n0` uses n0's public relays and DNS lookup: they see endpoint ids, addresses and timing,
//! never content.

use std::{collections::HashSet, net::SocketAddr, path::PathBuf, str::FromStr};

use anyhow::{Context, Result, bail};
use iroh::{
    Endpoint, EndpointAddr, EndpointId, RelayMode, SecretKey,
    endpoint::{PortmapperConfig, presets},
};
use tokio::{io::AsyncWriteExt, net::TcpStream};

const ALPN: &[u8] = b"agent-bridge/link/1";

fn usage() -> ! {
    eprintln!(
        "usage: ab-link id | listen --allow <id>[,<id>...] [--to 127.0.0.1:22] [--relay n0|none] [--port <udp port>] | dial <id> [--relay n0|none] [--addr <ip:port>]..."
    );
    std::process::exit(2)
}

fn key_path() -> PathBuf {
    if let Ok(p) = std::env::var("AB_LINK_KEY") {
        return PathBuf::from(p);
    }
    let base = std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("HOME").or_else(|| std::env::var_os("USERPROFILE")).map(|h| PathBuf::from(h).join(".config")))
        .unwrap_or_else(|| PathBuf::from("."));
    base.join("agent-bridge").join("ab-link.key")
}

/// This machine's secret key: 32 bytes, made on first use, readable by this user only
fn load_key() -> Result<SecretKey> {
    let p = key_path();
    if let Ok(b) = std::fs::read(&p) {
        let arr: [u8; 32] = b.as_slice().try_into().with_context(|| format!("{} isn't a key (32 bytes)", p.display()))?;
        return Ok(SecretKey::from_bytes(&arr));
    }
    let k = SecretKey::generate();
    if let Some(d) = p.parent() {
        std::fs::create_dir_all(d)?;
    }
    let tmp = p.with_extension("key.tmp");
    {
        let mut o = std::fs::OpenOptions::new();
        o.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            o.mode(0o600);
        }
        let mut f = o.open(&tmp).with_context(|| format!("can't create {}", tmp.display()))?;
        std::io::Write::write_all(&mut f, &k.to_bytes())?;
    }
    std::fs::rename(&tmp, &p)?;
    Ok(k)
}

#[derive(Clone, Copy, PartialEq)]
enum Relay {
    N0,
    None,
}

fn parse_relay(v: &str) -> Relay {
    match v {
        "n0" => Relay::N0,
        "none" => Relay::None,
        _ => usage(),
    }
}

/// The endpoint. Port mapping (UPnP, PCP, NAT-PMP: asking the router to forward a port) only helps a side that
/// accepts connections, and only through a relay's hole punching: the dialling side and a direct-only listener skip
/// it, which saves its gateway probes (seconds) at every start.
async fn endpoint(key: SecretKey, relay: Relay, alpns: Vec<Vec<u8>>, port: u16, accepts: bool) -> Result<Endpoint> {
    let mut b = match relay {
        Relay::N0 => Endpoint::builder(presets::N0),
        // No n0 service at all: no relay, no address lookup; direct addresses only
        Relay::None => Endpoint::builder(presets::Minimal).relay_mode(RelayMode::Disabled),
    };
    if !(accepts && relay == Relay::N0) {
        b = b.portmapper_config(PortmapperConfig::Disabled {});
    }
    if port != 0 {
        b = b.bind_addr(SocketAddr::from(([0, 0, 0, 0], port)))?;
    }
    Ok(b.secret_key(key).alpns(alpns).bind().await?)
}

#[tokio::main(flavor = "multi_thread", worker_threads = 2)]
async fn main() -> Result<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args.first().map(String::as_str) {
        Some("id") => {
            println!("{}", load_key()?.public());
            Ok(())
        }
        Some("listen") => listen(&args[1..]).await,
        Some("dial") => dial(&args[1..]).await,
        _ => usage(),
    }
}

async fn listen(a: &[String]) -> Result<()> {
    let mut allow: HashSet<EndpointId> = HashSet::new();
    let mut to: SocketAddr = "127.0.0.1:22".parse()?;
    let mut relay = Relay::N0;
    let mut port: u16 = 0;
    let mut i = 0;
    while i < a.len() {
        let v = a.get(i + 1).map(String::as_str).unwrap_or_else(|| usage());
        match a[i].as_str() {
            "--allow" => {
                for s in v.split(',').filter(|s| !s.is_empty()) {
                    allow.insert(EndpointId::from_str(s).with_context(|| format!("not an endpoint id: {s}"))?);
                }
            }
            "--to" => to = v.parse().context("--to is ip:port")?,
            "--port" => port = v.parse().context("--port is a UDP port")?,
            "--relay" => relay = parse_relay(v),
            _ => usage(),
        }
        i += 2;
    }
    if allow.is_empty() {
        bail!("--allow names the endpoint ids that may connect: a listener that lets anyone reach sshd isn't offered");
    }
    // Only to this machine's own SSH port: never a hop to another host
    if !to.ip().is_loopback() {
        bail!("--to is an address on this machine (127.0.0.1 or ::1)");
    }
    let ep = endpoint(load_key()?, relay, vec![ALPN.to_vec()], port, true).await?;
    eprintln!("ab-link: listening as {} for {} endpoint(s), to {to}", ep.id(), allow.len());
    loop {
        tokio::select! {
            _ = tokio::signal::ctrl_c() => break,
            inc = ep.accept() => {
                let Some(inc) = inc else { break };
                let allow = allow.clone();
                tokio::spawn(async move {
                    if let Err(e) = serve_one(inc, &allow, to).await {
                        eprintln!("ab-link: {e:#}");
                    }
                });
            }
        }
    }
    ep.close().await;
    Ok(())
}

async fn serve_one(inc: iroh::endpoint::Incoming, allow: &HashSet<EndpointId>, to: SocketAddr) -> Result<()> {
    let conn = inc.await?;
    let who = conn.remote_id();
    if conn.alpn() != ALPN || !allow.contains(&who) {
        conn.close(1u32.into(), b"not allowed");
        bail!("refused {who}: not on the allowlist");
    }
    let (mut send, mut recv) = conn.accept_bi().await?;
    let tcp = TcpStream::connect(to).await.with_context(|| format!("can't reach {to}"))?;
    let (mut tr, mut tw) = tcp.into_split();
    let up = async {
        tokio::io::copy(&mut recv, &mut tw).await?;
        tw.shutdown().await?;
        anyhow::Ok(())
    };
    let down = async {
        tokio::io::copy(&mut tr, &mut send).await?;
        send.finish()?;
        anyhow::Ok(())
    };
    let _ = tokio::try_join!(up, down);
    conn.close(0u32.into(), b"done");
    Ok(())
}

async fn dial(a: &[String]) -> Result<()> {
    let id = EndpointId::from_str(a.first().map(String::as_str).unwrap_or_else(|| usage())).context("not an endpoint id")?;
    let mut relay = Relay::N0;
    let mut addrs: Vec<SocketAddr> = vec![];
    let mut i = 1;
    while i < a.len() {
        let v = a.get(i + 1).map(String::as_str).unwrap_or_else(|| usage());
        match a[i].as_str() {
            "--relay" => relay = parse_relay(v),
            "--addr" => addrs.push(v.parse().context("--addr is ip:port")?),
            _ => usage(),
        }
        i += 2;
    }
    if relay == Relay::None && addrs.is_empty() {
        bail!("with --relay none, --addr gives the other machine's address (no lookup service is used)");
    }
    let ep = endpoint(load_key()?, relay, vec![], 0, false).await?;
    let mut target = EndpointAddr::new(id);
    for ad in addrs {
        target = target.with_ip_addr(ad);
    }
    let conn = ep.connect(target, ALPN).await.context("connecting")?;
    let (mut send, mut recv) = conn.open_bi().await?;
    let mut stdin = tokio::io::stdin();
    let mut stdout = tokio::io::stdout();
    let up = async {
        tokio::io::copy(&mut stdin, &mut send).await?;
        send.finish()?;
        anyhow::Ok(())
    };
    let down = async {
        tokio::io::copy(&mut recv, &mut stdout).await?;
        stdout.flush().await?;
        anyhow::Ok(())
    };
    // The session ends when the other side is done (sshd closed it; stdin may stay open), or when the other side
    // closes the connection (it refused this endpoint)
    let outcome = tokio::select! {
        r = down => r,
        r = up => r,
        e = conn.closed() => Err(anyhow::anyhow!("the other side closed the connection: {e}")),
    };
    conn.close(0u32.into(), b"done");
    // Out at once: the close frame needs a moment to leave, not the endpoint's whole drain period (which ssh would
    // wait for, as its ProxyCommand)
    let _ = tokio::time::timeout(std::time::Duration::from_millis(250), conn.closed()).await;
    match outcome {
        Ok(()) => std::process::exit(0),
        Err(e) => {
            eprintln!("ab-link: {e:#}");
            std::process::exit(1)
        }
    }
}
