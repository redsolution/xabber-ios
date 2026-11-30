# Security check after rebuilt app launch

Investigation, 2026-11-30. Andrew asks whether the recurring Security check is caused by login-counter drift. No authentication code was changed during this investigation.

This screen is CredentialsExpiredViewController, opened by Account.tokenShouldUpdate(). It is shared by locally missing/invalidated credentials, server credentials-expired and certain rejected token/secret authentications. It is not scheduled by a periodic ownership-check timer; its generic explanatory copy does not identify the actual cause.

For the observed launch at 05:26 local time (Asia/Yekaterinburg), redacted system logs identify the current test account and `credential lookup ... kind=password present=false`, followed by recoverable release. The password branch of AccountStreamDelegate requires reauthentication when no local credential can be read, without reserving a token/HOTP counter. No counter-mismatch evidence was found for this occurrence. Why the credential was missing/unreadable is not yet established; do not generalize the current evidence to all prior prompts.

The rebuilt app retains the registered bundle identity and legacy keychain access group in both Info.plist and the simulator binary's embedded __TEXT entitlement section. codesign's outer entitlement output is empty for this simulator binary, so it is insufficient by itself for checking that group.

Submitted the already-authorized test account password once to resume the pending cabinet verification. Logs then show password present=true and a new device secret stored, and Settings/cabinet display real API-backed Basic/300 MiB. No counter was manually changed, no account reset performed and no Premium entitlement granted.
