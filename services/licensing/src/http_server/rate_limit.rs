use crate::domain::AccountSubject;
use std::collections::BTreeMap;

const MAX_RATE_LIMIT_ACCOUNTS: usize = 10_000;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct RateLimitConfig {
    maximum_requests: u32,
    window_seconds: u64,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum HttpConfigurationError {
    RateLimit,
    Concurrency,
}

impl RateLimitConfig {
    pub fn new(maximum_requests: u32, window_seconds: u64) -> Result<Self, HttpConfigurationError> {
        if maximum_requests == 0
            || maximum_requests > 10_000
            || !(1..=3_600).contains(&window_seconds)
        {
            return Err(HttpConfigurationError::RateLimit);
        }
        Ok(Self {
            maximum_requests,
            window_seconds,
        })
    }
}

struct RateBucket {
    window_started: u64,
    requests: u32,
}

pub(super) struct AccountRateLimiter {
    config: RateLimitConfig,
    buckets: BTreeMap<AccountSubject, RateBucket>,
}

impl AccountRateLimiter {
    pub(super) fn new(config: RateLimitConfig) -> Self {
        Self {
            config,
            buckets: BTreeMap::new(),
        }
    }

    pub(super) fn check(&mut self, account: &AccountSubject, now: u64) -> Result<(), u64> {
        if self
            .buckets
            .values()
            .any(|bucket| bucket.window_started > now)
        {
            return Err(self.config.window_seconds);
        }
        self.buckets
            .retain(|_, bucket| now - bucket.window_started < self.config.window_seconds);
        if let Some(bucket) = self.buckets.get_mut(account) {
            if bucket.requests >= self.config.maximum_requests {
                let elapsed = now.saturating_sub(bucket.window_started);
                return Err(self.config.window_seconds.saturating_sub(elapsed).max(1));
            }
            bucket.requests += 1;
            return Ok(());
        }
        if self.buckets.len() >= MAX_RATE_LIMIT_ACCOUNTS {
            return Err(self.config.window_seconds);
        }
        self.buckets.insert(
            account.clone(),
            RateBucket {
                window_started: now,
                requests: 1,
            },
        );
        Ok(())
    }
}
