# Development workflow

- Use `develop` for normal integration. Keep the current branch history and other contributors' work intact. Wait for concurrent edits to finish before staging shared files.
- Group each feature with its tests. Check the exact staged diff, exclude credentials and local artifacts, then run the checks in `.github/workflows/develop.yml` on the combined changes.
- When asked to push development changes, push only `develop` without tags. Verify the remote commit and the checks for that commit. Report any pending or failed checks.
- Development work stops there. Keep `main`, release numbers, tags, distribution packages, download links and production deployments unchanged unless explicitly requested.
