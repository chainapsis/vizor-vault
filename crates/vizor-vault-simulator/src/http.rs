//! One bounded POST per connection, serviced serially by the same device.
use super::{LINE, Session};
use std::{
    fs::File,
    io::{self, BufRead, BufReader, Read, Write},
    net::{SocketAddr, TcpListener, TcpStream},
    time::Duration,
};
use zeroize::Zeroizing;

pub fn serve(addr: &str, path: &str) -> io::Result<u8> {
    let Ok(address) = addr.parse::<SocketAddr>() else {
        return Ok(20);
    };
    if !address.ip().is_loopback() {
        return Ok(20);
    }
    let listener = TcpListener::bind(address)?;
    let local = listener.local_addr()?;
    writeln!(File::create_new(path)?, "{}", local.port())?;
    let mut session = Session::new();
    for incoming in listener.incoming() {
        let mut stream = incoming?;
        let timeout = Some(Duration::from_secs(5));
        stream.set_read_timeout(timeout)?;
        stream.set_write_timeout(timeout)?;
        let Some(body) = request(&mut stream, &local.to_string()) else {
            let _ = stream.write_all(
                b"HTTP/1.1 400 Bad Request\r\nConnection: close\r\nContent-Length: 0\r\n\r\n",
            );
            continue;
        };
        let (reply, exit) = session.process(&body);
        write!(
            stream,
            "HTTP/1.1 200 OK\r\nConnection: close\r\nCache-Control: no-store\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n",
            reply.len()
        )?;
        stream.write_all(&reply)?;
        if let Some(code) = exit {
            return Ok(code);
        }
    }
    Ok(30)
}

fn request(stream: &mut TcpStream, authority: &str) -> Option<Zeroizing<Vec<u8>>> {
    let mut reader = BufReader::new(stream);
    let mut headers = reader.by_ref().take(LINE as u64).lines();
    if headers.next()?.ok()? != "POST /command HTTP/1.1" {
        return None;
    }
    let (mut host, mut json, mut len) = (false, false, None);
    loop {
        let line = headers.next()?.ok()?;
        if line.is_empty() {
            break;
        }
        let (key, value) = line.split_once(':')?;
        let value = value.trim();
        match key.to_ascii_lowercase().as_str() {
            "host" if !host && value == authority => host = true,
            "content-type"
                if !json
                    && value
                        .split(';')
                        .next()?
                        .trim()
                        .eq_ignore_ascii_case("application/json") =>
            {
                json = true
            }
            "content-length" if len.is_none() => len = Some(value.parse::<usize>().ok()?),
            "host" | "content-length" | "content-type" | "transfer-encoding" | "origin" => {
                return None;
            }
            _ => {}
        }
    }
    let len = len?;
    if !host || !json || !(1..=LINE).contains(&len) {
        return None;
    }
    let mut body = Zeroizing::new(vec![0; len]);
    reader.read_exact(&mut body).ok()?;
    Some(body)
}
