# Jomi data (copy for Windows builds)

A copy of the repository's `shared/help` and `shared/jomi`, so the Windows app can be built from the
`Windows platform` folder alone (for example from a shared folder on another machine).

The repository root `shared/` is the source of truth; when it is present the build uses it.
After editing it, refresh this copy (a test fails while they differ):

```bash
cp ../shared/help/zh/*.md shared/help/zh/ && cp ../shared/help/en/*.md shared/help/en/ && cp ../shared/jomi/*.json shared/jomi/
```
