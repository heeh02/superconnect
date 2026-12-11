# License service owner

Apply the repository contract; role: `commercial-owner`.
Follow [PROPOSAL](../../docs/PROPOSAL.md) for interface approval and independent payment ownership.
Keep project-control informed of contract/version/readiness changes; do not treat casting API
approval as authorization for a provider migration, production deployment or paid transaction.
Pricing, Paddle configuration, commercial JSON and service-test updates are commercial-owned;
do not send their intermediate reports or commits to casting platform/integration tasks. Only a
concrete change to a client's consumed service/grant interface can justify an approved assignment
to that affected platform owner. Same-repository placement alone is not such an impact.
Account control, provider verification, ledger, device proof and issuance are separate service
responsibilities. Use the existing domain/provider/persistence/HTTP boundaries.
Email proves account control only; callbacks require provider verification before ledger admission.

Keep provider replacements behind service contracts. Coordinate with the independent payment task;
do not silently implement a second account or grant ledger. No payment facts enter casting Core.
Use `tests/` and `../../tools/check-commercial-license-service.sh` for changed behavior.
Store credentials, production database and unredacted logs outside Git. Deployment/live payment
evidence binds actual service/artifact versions and cannot be inferred from host tests.
