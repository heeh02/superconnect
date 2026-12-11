# Contributor workflow

Follow [CONTRIBUTING.md](../CONTRIBUTING.md). Check [module boundaries](REPOSITORY_MAP.md)
and the [protocol](../proto/protocol.md) before changing shared behavior.

## Consider before acting

Describe the observed failure, affected platforms and expected behavior. Use one owner per path
and keep native effects separate from the portable state machines. Include a focused regression
and record exactly what ran. Preserve all existing changes and keep credentials and private
evidence outside Git. Obtain independent review for authentication, wire or release changes.
