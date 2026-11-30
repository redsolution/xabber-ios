# Security check after rebuilt app launch

Investigation, 2026-11-30. Andrew asks whether the recurring Security check is caused by login-counter drift. No authentication code was changed during this investigation.

This screen is CredentialsExpiredViewController, opened by Account.tokenShouldUpdate(). It is shared by locally missing/invalidated credentials, server credentials-expired and certain rejected token/secret authentications. It is not scheduled by a periodic ownership-check timer; its generic explanatory copy does not identify the actual cause.

For the observed launch at 05:26 local time (Asia/Yekaterinburg), redacted system logs identify the current test account and `credential lookup ... kind=password present=false`, followed by recoverable release. The password branch of AccountStreamDelegate requires reauthentication when no local credential can be read, without reserving a token/HOTP counter. No counter-mismatch evidence was found for this occurrence. Why the credential was missing/unreadable is not yet established; do not generalize the current evidence to all prior prompts.

The rebuilt app retains the registered bundle identity and legacy keychain access group in both Info.plist and the simulator binary's embedded __TEXT entitlement section. codesign's outer entitlement output is empty for this simulator binary, so it is insufficient by itself for checking that group.

Submitted the already-authorized test account password once to resume the pending cabinet verification. Logs then show password present=true and a new device secret stored, and Settings/cabinet display real API-backed Basic/300 MiB. No counter was manually changed, no account reset performed and no Premium entitlement granted.

## Reproduced development-session cause

After the final test run and reinstall, the prompt repeated with an explicit diagnostic: `source=localCredential reason=missingLocalCredential credentialKind=password counterReserved=false`. The test launcher was misconfigured: XcodeBuildMCP `test_sim` consumes its dedicated `testRunnerEnv` field, whereas the session's `env` values configure app launches. The previous calls supplied no testRunnerEnv, so the hosted test app could use the production Keychain service rather than the `.hosted-xctest` suffix.

AppRootCoordinator's onboarding branch calls clearKeyachain(); the current configuration has supports_multiaccounts=false, so that method clears the entire selected service. The test and real app share the legacy access group. This is a concrete route for the test app to erase saved credentials and explains the prompts associated with these test runs; it does not establish the cause of every historical prompt or a server counter problem. The correction is test-runner isolation, with the existing runtime isolation regression included explicitly. No production authentication code is changed.

## Final verification

With explicit test_sim.testRunnerEnv isolation, all 210 selected tests passed with no failures/skips, including HostedCredentialIsolationTests and its actual-process production-service exclusion check. After those tests, cold-launched the original xabber.ios without reinstalling or entering the password. Logs show `kind=secret present=true`, with authentication counter 1 reserved for the attempt (nextCounter=2). No Security check appeared. This establishes credential survival under the corrected test invocation and strongly corroborates the test Keychain cleanup route for the development-session prompts. Counter desynchronization was not the observed cause.
