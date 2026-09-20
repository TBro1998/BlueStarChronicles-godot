# Frozen Python compatibility fixtures

Generated from the Python backend preserved at commit
`c817907` **before** deleting the retired implementations.
All data is synthetic: test identities, a fixed clock and protocol-only world hashes.
The server secret and ticket in the fixture are public test values, not deployment credentials.

- `admission.sql`: legacy deployment, opaque ticket hash, schema and floating-point checkpoint.
- `domain.sql`: legacy colony events, Unicode resident identifier and field-v1 checkpoint.
- `scheduler.sql`: persisted sleeping allocation (must not wake on restart).
- `fixtures.json`: 212 successful/rejected rule transitions, canonical JSON expectations,
  old checkpoint/projection, and Python's expected receipt/projection after `release-go`.
- `manifest.json`: generator provenance and SHA-256 of the frozen data files.

The Go test reconstructs these databases in a temporary directory, verifies their hashes,
reads and continues the old state, then compares the resulting receipt and event chain
against the frozen Python expectations. No Python executable or retired service is needed.

Do not regenerate expected outputs with the implementation under test to hide a regression.
For a legitimate protocol/rule migration, add versioned fixtures and explicit upgrade tests;
keep these compatibility artifacts unchanged. To audit their provenance, retrieve the
old generator and service files from the source commit into a separate checkout.
