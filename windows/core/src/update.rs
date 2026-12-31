//! Whether a newer companion is out. This one has no updater: it says so, and links to the
//! download. It asks GitHub where its releases/latest page leads, which is the newest release's
//! tag, and sends nothing about the player or their devices.

use std::time::Duration;

pub const LATEST: &str = "https://github.com/joenye/brighter-pocket/releases/latest";
/// The newest installer itself: its name never changes (docs/releasing.md).
pub const INSTALLER: &str = "https://github.com/joenye/brighter-pocket/releases/latest/download/Brighter-Pocket-Companion-Setup.exe";

/// x.y.z of an address ending in /tag/vx.y.z.
fn tagged(address: &str) -> Option<[u32; 3]> {
    let mut parts = address.rsplit_once("/tag/v")?.1.split('.').map(|part| part.parse().ok());
    let version = [parts.next()??, parts.next()??, parts.next()??];
    parts.next().is_none().then_some(version)
}

fn newer_than(ours: &str, address: &str) -> Option<String> {
    let latest = tagged(address)?;
    (latest > tagged(&format!("/tag/v{ours}"))?).then(|| latest.map(|part| part.to_string()).join("."))
}

/// The newest release's version, if it is newer than this one; None too when GitHub can't be asked.
pub async fn newer() -> Option<String> {
    let client = reqwest::Client::builder()
        .redirect(reqwest::redirect::Policy::none())
        .timeout(Duration::from_secs(20))
        .user_agent("Brighter-Pocket-Companion")
        .build()
        .ok()?;
    let answer = client.head(LATEST).send().await.ok()?;
    newer_than(env!("CARGO_PKG_VERSION"), answer.headers().get("location")?.to_str().ok()?)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_newer_release_is_offered() {
        let at = |tag: &str| format!("https://github.com/joenye/brighter-pocket/releases/tag/{tag}");
        assert_eq!(newer_than("1.0.0", &at("v1.0.1")).as_deref(), Some("1.0.1"));
        assert_eq!(newer_than("1.9.0", &at("v1.10.0")).as_deref(), Some("1.10.0"));
        for other in ["v1.0.0", "v0.9.7", "v1.1", "v1.1.0.0", "v1.1.0-beta", "latest", "v"] {
            assert_eq!(newer_than("1.0.0", &at(other)), None, "{other}");
        }
        assert_eq!(newer_than("1.0.0", "https://github.com/login"), None);
    }

    /// Against GitHub itself, with Windows' own TLS: cargo test -p pocket-setup github -- --ignored
    #[cfg(windows)]
    #[tokio::test]
    #[ignore = "uses the network"]
    async fn github_says_which_release_is_the_latest() {
        let client = reqwest::Client::builder().redirect(reqwest::redirect::Policy::none()).build().unwrap();
        let answer = client.head(LATEST).send().await.unwrap();
        assert!(tagged(answer.headers()["location"].to_str().unwrap()).is_some());
    }
}
