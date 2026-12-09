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
}
