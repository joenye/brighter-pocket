//! What Brighter Pocket Companion for Windows does (docs/windows.md), without its window: finds
//! the iPhone or iPad over Apple's USB driver (and installs that where there is none), signs in to the player's Apple Account, signs the
//! Pocket app this companion carries with it, installs it, and gives it the signing identity it
//! needs to sign the game itself. The game is never here: Pocket downloads it from Steam.

pub mod account;
pub mod bundle;
pub mod device;
pub mod driver;
pub mod identity;
pub mod install;
pub mod limit;
pub mod problem;
pub mod record;
pub mod update;
pub mod words;

pub use problem::{Problem, Step};

/// Once, before anything else: without it a failed request to Apple says nothing of why.
pub fn init() {
    let _ = isideload::init();
}

/// The name this companion goes by: in the phone's pairing, and beside its certificate in the
/// player's Apple Account.
pub const NAME: &str = "Brighter Pocket Companion";

#[cfg(test)]
mod tests {
    #[test]
    fn the_version_is_the_releases() {
        assert_eq!(include_str!("../../../VERSION").trim(), env!("CARGO_PKG_VERSION"));
    }
}
