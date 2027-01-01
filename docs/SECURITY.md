# Security

The repository's security policy is [SECURITY.md](../SECURITY.md) at the
repository root. It lists the supported versions and explains how to report a
vulnerability privately through GitHub.

Read that policy before reporting a suspected vulnerability. Do not open a
public issue for one.

## Related reference

- [Formal verification and executable contracts](formal-verification.md)
  describes the input validation and safety guards that run in every mode, the
  development and CI contracts, and what is not formally proved.
- [Persistence](persistence.md#marshal) covers model files and the advice to
  prefer JSON and load a marshalled model only from a source you trust.
