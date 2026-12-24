//! Optional public Reticulum directory. Import endpoints only, never provider
//! configurations. No contact/account/device information is part of a request.
use crate::client::{field, list};
use crate::settings;
use anyhow::{ensure, Result};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::net::IpAddr;
use std::path::Path;
use std::time::Duration;

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Endpoint {
    pub host: String,
    pub port: u16,
}
fn public(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V6(v) => v.segments()[0] & 0xe000 == 0x2000 && v.segments()[..2] != [0x2001, 0xdb8],
        IpAddr::V4(v) => {
            let [a, b, c, _] = v.octets();
            !v.is_private()
                && !v.is_loopback()
                && !v.is_link_local()
                && !v.is_documentation()
                && a != 0
                && a < 224
                && !matches!(
                    (a, b, c),
                    (100, 64..=127, _) | (192, 0, _) | (192, 88, 99) | (198, 18..=19, _)
                )
        }
    }
}
fn parse(v: &Value) -> Option<Endpoint> {
    if v["status"] != "online"
        || v["network"] != "clearnet"
        || !matches!(field(v, "type"), "tcp" | "backbone")
        || v["transportEnabled"] == false
        || !field(v, "networkId").is_empty()
        || v["transportId"] == "682e34edf6dd0daa867831ebc9b4e204"
        || field(v, "name").to_lowercase().contains("rmap")
    {
        return None;
    }
    if field(v, "config")
        .lines()
        .filter_map(|s| s.split_once('='))
        .any(|(key, value)| {
            !value.trim().is_empty()
                && matches!(
                    key.trim().to_ascii_lowercase().as_str(),
                    "network_name" | "passphrase" | "ifac_netname" | "ifac_netkey"
                )
        })
    {
        return None;
    }
    let host = v
        .get("host")
        .or_else(|| v.get("address"))?
        .as_str()?
        .trim()
        .trim_end_matches('.')
        .to_ascii_lowercase();
    let port = if let Some(n) = v["port"].as_u64() {
        u16::try_from(n).ok()?
    } else {
        field(v, "port").parse().ok()?
    };
    if port == 0 || host.len() > 253 {
        return None;
    }
    if let Ok(ip) = host.parse::<IpAddr>() {
        if !public(ip) {
            return None;
        }
    } else if !host.contains('.')
        || !host.bytes().any(|b| b.is_ascii_alphabetic())
        || ["onion", "i2p", "local", "localhost", "rmap.world"]
            .iter()
            .any(|s| host == *s || host.ends_with(&format!(".{s}")))
        || !host.split('.').all(|label| {
            (1..=63).contains(&label.len())
                && !label.starts_with('-')
                && !label.ends_with('-')
                && label
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b == b'-')
        })
    {
        return None;
    }
    Some(Endpoint { host, port })
}
pub fn load(root: &Path) -> Result<Vec<Endpoint>> {
    let cache = root.join("public-nodes.json");
    if cache
        .metadata()
        .and_then(|m| m.modified())
        .ok()
        .and_then(|t| t.elapsed().ok())
        .is_some_and(|age| age < Duration::from_secs(6 * 3600))
    {
        if let Ok(Some(nodes)) = settings::read::<Vec<Endpoint>>(&cache) {
            return Ok(nodes);
        }
    }
    let config = ureq::Agent::config_builder()
        .max_redirects(0)
        .timeout_global(Some(Duration::from_secs(7)))
        .build();
    let http = ureq::Agent::new_with_config(config);
    let mut nodes = vec![];
    for suffix in ["submitted?status=online", "discovered"] {
        let url = format!("https://directory.rns.recipes/api/directory/{suffix}");
        let Ok(mut response) = http.get(&url).call() else {
            continue;
        };
        if !response.status().is_success() {
            continue;
        }
        let Ok(bytes) = response
            .body_mut()
            .with_config()
            .limit(4 * 1024 * 1024)
            .read_to_vec()
        else {
            continue;
        };
        if let Ok(doc) = serde_json::from_slice::<Value>(&bytes) {
            nodes.extend(list(&doc["data"]).iter().filter_map(parse));
        }
    }
    ensure!(
        !nodes.is_empty(),
        "Не удалось загрузить список. Можно указать TCP-узел вручную."
    );
    nodes.sort_by(|a, b| (&a.host, a.port).cmp(&(&b.host, b.port)));
    nodes.dedup_by(|a, b| a.host == b.host && a.port == b.port);
    let _ = settings::save(&cache, serde_json::to_vec(&nodes)?);
    Ok(nodes)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    #[test]
    fn directory_excludes_private_or_protected_nodes() {
        let mut row = json!({"host":"Node.example.org","port":"4242","network":"clearnet","type":"tcp","status":"online"});
        assert_eq!(parse(&row).unwrap().host, "node.example.org");
        for host in [
            "127.0.0.1",
            "192.168.10.1",
            "::1",
            "10.0.0.5",
            "::ffff:127.0.0.1",
            "bad\naddr",
            "test.local",
            "127.1",
            "rmap.world",
        ] {
            row["host"] = json!(host);
            assert!(parse(&row).is_none());
        }
        row["host"] = json!("node.example.org");
        row["config"] = json!("ifac_netkey = secret");
        assert!(parse(&row).is_none());
    }
}
