use superconnect_license_service_domain::{
    ChallengeMaterialGenerator, EntropyError, SecureEntropy, SystemSecureEntropy,
};

struct FixedEntropy {
    value: u8,
}

impl SecureEntropy for FixedEntropy {
    fn fill(&mut self, destination: &mut [u8]) -> Result<(), EntropyError> {
        destination.fill(self.value);
        self.value = self.value.wrapping_add(0x11);
        Ok(())
    }
}

struct FailedEntropy;

impl SecureEntropy for FailedEntropy {
    fn fill(&mut self, _destination: &mut [u8]) -> Result<(), EntropyError> {
        Err(EntropyError::Source)
    }
}

#[test]
fn challenge_and_token_ids_use_distinct_bounded_canonical_random_material() {
    let mut generator = ChallengeMaterialGenerator::new(FixedEntropy { value: 0x11 });
    let challenge = generator.challenge().unwrap();
    assert_eq!(challenge.id(), "ch_EREREREREREREREREREREQ");
    assert_eq!(challenge.nonce(), &[0x11; 32]);
    let token_id = generator.token_id().unwrap();
    assert_eq!(token_id, "gr_IiIiIiIiIiIiIiIiIiIiIg");
    assert!(!challenge.id().contains('='));
    assert!(!token_id.contains('='));
    assert!(challenge.id().len() <= 128);
    assert!(token_id.len() <= 128);
}

#[test]
fn entropy_failure_and_all_zero_output_fail_closed() {
    assert_eq!(
        ChallengeMaterialGenerator::new(FailedEntropy)
            .challenge()
            .unwrap_err(),
        EntropyError::Source
    );
    assert_eq!(
        ChallengeMaterialGenerator::new(FixedEntropy { value: 0 })
            .challenge()
            .unwrap_err(),
        EntropyError::Invalid
    );
    assert_eq!(
        ChallengeMaterialGenerator::new(FixedEntropy { value: 0 })
            .token_id()
            .unwrap_err(),
        EntropyError::Invalid
    );
}

#[test]
fn system_entropy_produces_nonzero_unique_material() {
    let mut generator = ChallengeMaterialGenerator::new(SystemSecureEntropy);
    let first = generator.challenge().unwrap();
    let second = generator.challenge().unwrap();
    assert_ne!(first.id(), second.id());
    assert_ne!(first.nonce(), second.nonce());
    assert!(first.nonce().iter().any(|byte| *byte != 0));
    assert_ne!(generator.token_id().unwrap(), generator.token_id().unwrap());
}
