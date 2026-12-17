use std::sync::Arc;
use base64::engine::general_purpose::STANDARD as BASE64;
use base64::Engine;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::broadcast;

const WS_GUID: &str = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";

/// Pure-Rust RFC 3174 SHA-1 solely for RFC 6455 Sec-WebSocket-Accept handshake.
fn sha1_digest(input: &[u8]) -> [u8; 20] {
    let mut h: [u32; 5] = [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0];
    let mut msg = input.to_vec();
    let bit_len = (input.len() as u64) * 8;
    msg.push(0x80);
    while (msg.len() % 64) != 56 {
        msg.push(0);
    }
    msg.extend_from_slice(&bit_len.to_be_bytes());

    for chunk in msg.chunks_exact(64) {
        let mut w = [0u32; 80];
        for i in 0..16 {
            w[i] = u32::from_be_bytes([
                chunk[i * 4],
                chunk[i * 4 + 1],
                chunk[i * 4 + 2],
                chunk[i * 4 + 3],
            ]);
        }
        for i in 16..80 {
            w[i] = (w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16]).rotate_left(1);
        }
        let [mut a, mut b, mut c, mut d, mut e] = h;
        for (i, &word) in w.iter().enumerate() {
            let (f, k) = match i {
                0..=19 => ((b & c) | ((!b) & d), 0x5A827999),
                20..=39 => (b ^ c ^ d, 0x6ED9EBA1),
                40..=59 => ((b & c) | (b & d) | (c & d), 0x8F1BBCDC),
                _ => (b ^ c ^ d, 0xCA62C1D6),
            };
            let temp = a
                .rotate_left(5)
                .wrapping_add(f)
                .wrapping_add(e)
                .wrapping_add(k)
                .wrapping_add(word);
            e = d;
            d = c;
            c = b.rotate_left(30);
            b = a;
            a = temp;
        }
        h[0] = h[0].wrapping_add(a);
        h[1] = h[1].wrapping_add(b);
        h[2] = h[2].wrapping_add(c);
        h[3] = h[3].wrapping_add(d);
        h[4] = h[4].wrapping_add(e);
    }

    let mut out = [0u8; 20];
    for (i, word) in h.iter().enumerate() {
        out[i * 4..i * 4 + 4].copy_from_slice(&word.to_be_bytes());
    }
    out
}

pub fn compute_websocket_accept(client_key: &str) -> String {
    let combined = format!("{}{WS_GUID}", client_key.trim());
    BASE64.encode(sha1_digest(combined.as_bytes()))
}

fn encode_ws_binary_frame(payload: &[u8]) -> Vec<u8> {
    let mut frame = Vec::with_capacity(payload.len() + 10);
    frame.push(0x82); // FIN + Binary frame
    let len = payload.len();
    if len < 126 {
        frame.push(len as u8);
    } else if len <= 65535 {
        frame.push(126);
        frame.extend_from_slice(&(len as u16).to_be_bytes());
    } else {
        frame.push(127);
        frame.extend_from_slice(&(len as u64).to_be_bytes());
    }
    frame.extend_from_slice(payload);
    frame
}

#[derive(Clone)]
pub struct WsRelayBroadcaster {
    tx: broadcast::Sender<Arc<Vec<u8>>>,
}

impl WsRelayBroadcaster {
    pub fn receiver_count(&self) -> usize {
        self.tx.receiver_count()
    }

    pub fn subscribe(&self) -> broadcast::Receiver<Arc<Vec<u8>>> {
        self.tx.subscribe()
    }

    pub fn send_frame(&self, payload: &[u8]) {
        if self.tx.receiver_count() == 0 {
            return;
        }
        let framed = Arc::new(encode_ws_binary_frame(payload));
        let _ = self.tx.send(framed);
    }
}

async fn handle_ws_client(mut stream: TcpStream, mut rx: broadcast::Receiver<Arc<Vec<u8>>>) {
    let _ = stream.set_nodelay(true);
    let mut buf = [0u8; 2048];
    let Ok(n) = stream.read(&mut buf).await else {
        return;
    };
    let req = String::from_utf8_lossy(&buf[..n]);
    let key = req.lines().find_map(|line| {
        let lower = line.to_ascii_lowercase();
        if lower.starts_with("sec-websocket-key:") {
            Some(line.split(':').nth(1)?.trim().to_string())
        } else {
            None
        }
    });
    let Some(key) = key else {
        return;
    };
    let accept = compute_websocket_accept(&key);
    let handshake = format!(
        "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {accept}\r\n\r\n"
    );
    if stream.write_all(handshake.as_bytes()).await.is_err() {
        return;
    }

    loop {
        match rx.recv().await {
            Ok(framed) => {
                if stream.write_all(&framed).await.is_err() {
                    break;
                }
            }
            Err(broadcast::error::RecvError::Lagged(_)) => continue,
            Err(broadcast::error::RecvError::Closed) => break,
        }
    }
}

pub async fn spawn_loopback_ws_relay() -> std::io::Result<(String, WsRelayBroadcaster)> {
    let listener = TcpListener::bind("127.0.0.1:0").await?;
    let port = listener.local_addr()?.port();
    let (tx, _) = broadcast::channel::<Arc<Vec<u8>>>(64);
    let broadcaster = WsRelayBroadcaster { tx: tx.clone() };

    tokio::spawn(async move {
        while let Ok((stream, _)) = listener.accept().await {
            let rx = tx.subscribe();
            tokio::spawn(handle_ws_client(stream, rx));
        }
    });

    Ok((format!("ws://127.0.0.1:{port}"), broadcaster))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rfc6455_accept_key_matches_standard_vector() {
        assert_eq!(
            compute_websocket_accept("dGhlIHNhbXBsZSBub25jZQ=="),
            "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="
        );
        let frame = encode_ws_binary_frame(&[0, 0, 0, 1, 0x67]);
        assert_eq!(frame[0], 0x82);
        assert_eq!(frame[1], 5);
        assert_eq!(&frame[2..], &[0, 0, 0, 1, 0x67]);
    }

    #[test]
    fn broadcaster_skips_when_idle_and_shares_framed_arc_when_subscribed() {
        let (tx, _) = broadcast::channel::<Arc<Vec<u8>>>(4);
        let broadcaster = WsRelayBroadcaster { tx };
        assert_eq!(broadcaster.receiver_count(), 0);
        broadcaster.send_frame(&[1, 2, 3]);

        let mut rx = broadcaster.subscribe();
        assert_eq!(broadcaster.receiver_count(), 1);
        broadcaster.send_frame(&[0xAA, 0xBB]);
        let received = rx.try_recv().expect("framed payload received");
        assert_eq!(&*received, &[0x82, 2, 0xAA, 0xBB]);
    }
}
