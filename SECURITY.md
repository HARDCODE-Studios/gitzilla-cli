# Security policy

GitZilla is intended to transfer files only to servers you are authorized to administer.

## Reporting a vulnerability

Send a private email to [info@hardcode-studios.com](mailto:info@hardcode-studios.com) with the subject **GitZilla security report**. Please include:

- The affected release or commit and Windows/PowerShell version.
- The affected command and a sanitized reproduction using sample files.
- The observed impact and expected safe behavior.
- Any known mitigating steps.

Do not open public issues for security vulnerabilities. Do not send live server credentials, private keys, customer data or full configuration exports. Replace hosts and account identifiers with synthetic values.

## Safe use

- Prefer SFTP with verified host keys or FTPS with an appropriately verified certificate.
- Store credentials outside the tracked configuration; use environment-variable or dedicated session references where appropriate.
- Review a dry run before deployment. Remote deletes are disabled by default; enable them only intentionally after reviewing the selected files.
- Test against a disposable repository and authorized staging environment before using a changed release on production.
- Never use automated tools to test servers you do not own or have permission to test.
