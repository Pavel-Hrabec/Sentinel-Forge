# Sentinel Forge maintenance

Sentinel-Forge is the maintained project for the consolidated Forge, LogSeeder and ARTEX functionality. Commit changes on `main` and push completed, verified updates to `origin/main`, as requested by the repository owner.

Preserve the existing S1-S3 entry point and reuse the shared ingestion and rule helpers. Keep original third-party attribution in LICENSE and NOTICE.md. Dataset files, local workspace configuration, credentials, deployment receipts and generated runtime data stay outside Git.

For live work in this Development workspace, use the existing DEV-Security-Monitoring workspace specified by the parent AGENTS.md. Tests and documentation should use example configuration and offline previews whenever cloud writes are unnecessary.
