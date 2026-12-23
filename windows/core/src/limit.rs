//! How long a sign-in or an install may go without a sign of life. The time the player takes to
//! answer a question does not count: only Apple's servers and the device are being timed.

use std::sync::{Mutex, PoisonError};
use std::time::Duration;

use tokio::time::{Instant, sleep_until};

/// Said by work that was given up (problem.rs has the words for it).
pub const STALLED: &str = "nothing happened for too long";
pub const SIGN_IN: Duration = Duration::from_secs(3 * 60);
/// Signing and installing say little while they go on, on a slow PC or an old device most of all.
pub const INSTALL: Duration = Duration::from_secs(10 * 60);

pub struct Pulse(Mutex<State>);
#[derive(Clone, Copy)]
struct State {
    last: Instant,
    asking: bool,
}

impl Default for Pulse {
    fn default() -> Self {
        Self(Mutex::new(State { last: Instant::now(), asking: false }))
    }
}

impl Pulse {
    fn set(&self, asking: bool) {
        *self.0.lock().unwrap_or_else(PoisonError::into_inner) = State { last: Instant::now(), asking };
    }
    /// The work started, or got further; the player answered.
    pub fn beat(&self) {
        self.set(false);
    }
    /// The player is being asked: no limit until the next beat.
    pub fn asking(&self) {
        self.set(true);
    }
    /// Returns once `limit` has gone by without a beat.
    pub async fn stopped(&self, limit: Duration) {
        loop {
            let State { last, asking } = *self.0.lock().unwrap_or_else(PoisonError::into_inner);
            let (now, end) = (Instant::now(), last + limit);
            if !asking && now >= end {
                return;
            }
            sleep_until(if asking { now + limit.min(Duration::from_secs(1)) } else { end }).await;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::time::{sleep, timeout};

    #[tokio::test(start_paused = true)]
    async fn only_silence_counts_and_not_the_players() {
        let (pulse, limit) = (Pulse::default(), Duration::from_secs(60));
        let quiet = |seconds| {
            let pulse = &pulse;
            async move { timeout(Duration::from_secs(seconds), pulse.stopped(limit)).await.is_err() }
        };
        assert!(quiet(50).await);
        pulse.beat();
        assert!(quiet(50).await);
        pulse.asking();
        assert!(quiet(3600).await);
        pulse.beat();
        assert!(quiet(50).await);
        sleep(Duration::from_secs(20)).await;
        assert!(!quiet(1).await);
    }
}
