# Release records

> [!CAUTION]
> **Generated promotion records** - do not hand-edit.

Each `v<major>.<minor>.yaml` here is the authoritative record of one release:

- the rc it was promoted from
- the exact commit that was built
- the manifest digest of every published stage
- what every published stage installed where a pin cannot say it: the distribution point release
  and archive snapshot, the compilers, the standard libraries with their package versions and ABI levels, and the
  toolchain commands
- which stage first carries each of them, in `introduced:`, which no single image can be asked

Merging a pull request that adds one **is** the promotion: the digests are re-tagged as the release, byte-identical to the candidate that was validated.

> [!CAUTION]
> The **files are immutable once merged**
> editing one is how an already-shipped version would get silently re-promoted to different bytes, so the workflows refuse modified or deleted records.  
> Hand-writing one is how you ship an image nobody tested - the schema will pass, the review is the only guard.

## Additional resources

- Schema and validation: [scripts/internal/host/check_release_file.py](../scripts/internal/host/check_release_file.py).
- Process: [docs/RELEASE_PROCESS.md](../docs/RELEASE_PROCESS.md).
