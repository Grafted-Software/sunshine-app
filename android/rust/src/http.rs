//! The server transport: ureq with rustls and the Mozilla root store (`webpki-roots`), so nothing depends on the
//! phone maker's certificate store or on a Java callback.

use std::time::Duration;

use crate::core::api::Transport;

pub struct Http {
    agent: ureq::Agent,
}

impl Http {
    pub fn new() -> Http {
        let config = ureq::Agent::config_builder()
            .http_status_as_error(false)
            .timeout_global(Some(Duration::from_secs(30)))
            .user_agent(concat!("Sunshine-Android/", env!("CARGO_PKG_VERSION")))
            .build();
        Http { agent: config.into() }
    }
}

impl Transport for Http {
    fn send(&self, method: &str, url: &str, bearer: Option<&str>, body: Option<&[u8]>) -> Result<(u16, Vec<u8>), ()> {
        let mut req = ureq::http::Request::builder().method(method).uri(url);
        if let Some(token) = bearer {
            req = req.header("Authorization", format!("Bearer {token}"));
        }
        let response = match body {
            Some(b) => {
                let req = req.header("Content-Type", "application/json").body(b.to_vec()).map_err(|_| ())?;
                self.agent.run(req)
            }
            None => self.agent.run(req.body(()).map_err(|_| ())?),
        };
        let mut response = response.map_err(|_| ())?;
        let status = response.status().as_u16();
        let data = response.body_mut().with_config().limit(16 * 1024 * 1024).read_to_vec().map_err(|_| ())?;
        Ok((status, data))
    }

    /// A model download (22 MB and 102 MB): streamed to `sink` in chunks, with no size limit and no overall time limit
    /// (the core checks the size and SHA-256 as it goes), only a minute to start answering. Through `send` it hit the 16 MB body limit
    /// and the 30 s timeout (beta.2).
    fn download(&self, url: &str, bearer: Option<&str>, sink: &mut dyn FnMut(&[u8]) -> bool) -> Result<u16, ()> {
        use std::io::Read;
        let mut req = ureq::http::Request::builder().method("GET").uri(url);
        if let Some(token) = bearer {
            req = req.header("Authorization", format!("Bearer {token}"));
        }
        let req = self
            .agent
            .configure_request(req.body(()).map_err(|_| ())?)
            .timeout_global(None)
            .timeout_recv_body(None)
            .timeout_recv_response(Some(Duration::from_secs(60)))
            .build();
        let mut response = self.agent.run(req).map_err(|_| ())?;
        let status = response.status().as_u16();
        if !(200..300).contains(&status) {
            return Ok(status);
        }
        let mut reader = response.body_mut().with_config().limit(u64::MAX).reader();
        let mut buf = vec![0u8; 256 * 1024];
        loop {
            let n = reader.read(&mut buf).map_err(|_| ())?;
            if n == 0 {
                return Ok(status);
            }
            if !sink(&buf[..n]) {
                return Err(());
            }
        }
    }
}
