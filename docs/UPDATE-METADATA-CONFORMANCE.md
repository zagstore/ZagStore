# Update metadata conformance

`scripts/test-zag-v2-vector-conformance.sh` runs the Python reference vector
(`scripts/zag-v2-test-vector.py`) against the app's verified update pipeline:
`ZagUpdateMetadataV2` verification and validation plus the Keychain rollback
store. It uses only the vector's public test keys and disposable Keychain
state, and makes no network requests.

```sh
bash scripts/test-zag-v2-vector-conformance.sh
# set PYTHON if the default python3 lacks the cryptography package
```

## Result categories

| Output | Meaning | Effect |
|---|---|---|
| `PASS` | A mandatory check passed. | none |
| `KNOWN GAP` | A documented discrepancy below is still present. | none, but reported on every run |
| `FAIL` | A regression, a new discrepancy, or a change to the known-gap inventory. | the suite fails |

Mandatory checks cover the reference and positive envelopes, every signed
negative case not listed below, the canonical JSON differential corpus,
sequence conflict, increase and replay, untrusted and wrong-key rotation,
channel binding, and the artifact digest binding.

A negative case that is accepted and not listed below fails the suite. A
known gap that starts being rejected also fails the suite, printing the case's
`ipaURL`, `minimumIOSVersion` and the rejection error as evidence. The fix
must then remove the case from the list in
`scripts/test-zag-v2-vector-conformance.swift` and from this document in the
same change, so the inventory stays exact.

## Known gaps

None remaining in the previously documented eleven-case inventory.

Both the app verifier and the offline publisher require an
unambiguous HTTPS GitHub release URL with exactly one release
tag and one asset filename, using the permitted ASCII characters.

Credentials, explicit ports, fragments, queries, encoded path
separators, traversal components and missing path components
are rejected. Version fields require ASCII numeric components.

All previously tolerated cases are retained as mandatory negative
regression tests. Rejections must leave rollback state unchanged.

Signature verification, production trust anchors, channel binding,
metadata lifetime and authenticated artifact hashes are unchanged.
