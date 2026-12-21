use serde_json::{Value, json};
use std::{
    fs,
    io::{Read, Write},
    net::TcpStream,
    path::PathBuf,
    process::{Child, Command},
    time::{Duration, Instant},
};

struct Server(Child, PathBuf);
impl Drop for Server {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
        let _ = fs::remove_file(self.1.join("port"));
        let _ = fs::remove_dir(&self.1);
    }
}

#[test]
fn only_loopback_can_host_a_device() {
    let dir = std::env::temp_dir().join(format!("vault-sim-test-{}", std::process::id()));
    fs::create_dir(&dir).unwrap();
    let path = dir.join("port");
    let launch = |addr: &str| {
        Command::new(env!("CARGO_BIN_EXE_vault-sim"))
            .args(["serve", "--listen", addr, "--port-file"])
            .arg(&path)
            .spawn()
            .unwrap()
    };
    let mut server = Server(launch("0.0.0.0:0"), dir);
    let deadline = Instant::now() + Duration::from_secs(30);
    let tick = || {
        assert!(Instant::now() < deadline, "server timeout");
        std::thread::sleep(Duration::from_millis(10));
    };
    while server.0.try_wait().unwrap().is_none() {
        tick()
    }
    assert_eq!(server.0.wait().unwrap().code(), Some(20));
    assert!(!path.exists());
    let fixture: Value = serde_json::from_str(include_str!(
        "../../../fixtures/native-vault/receive-addresses.json"
    ))
    .unwrap();
    let check = json!({"op":"verify_address","payload":fixture["cases"][0]["address"]});
    for (commands, exit) in [
        (
            vec![
                (
                    json!({"op":"open","account":"pass-a","pq_keys":false}),
                    json!({"event":"ready","network":"testnet"}),
                ),
                (
                    check.clone(),
                    json!({"event":"address_verified","verdict":4}),
                ),
                (json!({"op":"close"}), json!({"event":"closed"})),
            ],
            0,
        ),
        (
            vec![
                (
                    json!({"op":"open","account":"base","network":"mainnet","pq_keys":false}),
                    json!({"event":"ready","network":"mainnet"}),
                ),
                (
                    check.clone(),
                    json!({"event":"address_verified","verdict":9}),
                ),
                (
                    json!({"op":"switch_network","network":"testnet"}),
                    json!({"event":"ready","network":"testnet"}),
                ),
                (check, json!({"event":"address_verified","verdict":1})),
                (
                    json!({"op":"feed","ur":"ur:unknown/abcd"}),
                    json!({"event":"refused","status":"UnsupportedRequest"}),
                ),
            ],
            10,
        ),
    ] {
        server.0 = launch("127.0.0.1:0");
        let port = loop {
            if let Some(port) = fs::read_to_string(&path)
                .ok()
                .and_then(|s| s.trim().parse::<u16>().ok())
            {
                break port;
            }
            tick()
        };
        for (i, (mut command, expected)) in commands.into_iter().enumerate() {
            command["seq"] = json!(i + 1);
            command["v"] = json!(2);
            let body = command.to_string();
            let mut stream = TcpStream::connect(("127.0.0.1", port)).unwrap();
            stream
                .set_read_timeout(Some(Duration::from_secs(10)))
                .unwrap();
            write!(stream,"POST /command HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{body}",body.len()).unwrap();
            let mut response = String::new();
            stream.take(8192).read_to_string(&mut response).unwrap();
            let (header, data) = response.split_once("\r\n\r\n").unwrap();
            assert!(header.starts_with("HTTP/1.1 200 "));
            let reply: Value = serde_json::from_str(data).unwrap();
            assert_eq!(reply["seq"], i + 1);
            for (key, value) in expected.as_object().unwrap() {
                assert_eq!(&reply[key], value);
            }
        }
        while server.0.try_wait().unwrap().is_none() {
            tick()
        }
        assert_eq!(server.0.wait().unwrap().code(), Some(exit));
        fs::remove_file(&path).unwrap();
    }
}
